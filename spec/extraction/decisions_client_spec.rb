# frozen_string_literal: true

require "json"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/decisions_client"
require_relative "../support/gemini_http_client"

RSpec.describe SchoolBell::Extraction::DecisionsClient do
  include GeminiHttpClientSpecHelpers

  let(:api_key) { "test-secret-api-key" }
  let(:model) { "gemini-3.5-flash-lite" }
  let(:endpoint) { "https://generativelanguage.googleapis.com/v1beta/decisions" }
  let(:quota_breaker) { instance_double(SchoolBell::Ingestion::QuotaBreaker) }
  let(:client) { described_class.new(api_key: api_key, model: model, quota_breaker: quota_breaker) }

  let(:input) { { new_events: [{ id: "e0", title: "Swimming Carnival" }], candidates: [] } }
  let(:questions) do
    {
      "e0_rel" => {
        type: "noul",
        instructions: "Is this a genuine upcoming school event for families?"
      }
    }
  end
  let(:answers_payload) { { "e0_rel" => { "score" => 0.94 } } }
  let(:success_body) { { "answers" => answers_payload }.to_json }

  before do
    WebMock.disable_net_connect!
    allow(quota_breaker).to receive(:consume!).and_return(1)
  end

  describe "#decide" do
    it "sends POST /v1beta/decisions with x-goog-api-key header (never ?key=) and returns answers" do
      stub = stub_request(:post, endpoint)
             .with(
               headers: {
                 "Content-Type" => "application/json",
                 "x-goog-api-key" => api_key
               }
             ) do |req|
               body = JSON.parse(req.body)
               req.uri.query.nil? &&
                 body["model"] == model &&
                 body["input"] == JSON.generate(input) &&
                 body["questions"] == JSON.parse(JSON.generate(questions))
             end
             .to_return(status: 200, body: success_body, headers: { "Content-Type" => "application/json" })

      expect(quota_breaker).to receive(:consume!).once
      result = client.decide(input: input, questions: questions)

      expect(stub).to have_been_requested.once
      expect(result).to eq(answers_payload)
    end

    it "uses a custom Faraday connection when provided" do
      stubs = Faraday::Adapter::Test::Stubs.new do |stub|
        stub.post("/v1beta/decisions") do |env|
          expect(env.request_headers["x-goog-api-key"]).to eq(api_key)
          [200, { "Content-Type" => "application/json" }, success_body]
        end
      end
      conn = Faraday.new(url: described_class::BASE_URL) { |f| f.adapter :test, stubs }
      custom_client = described_class.new(
        api_key: api_key, model: model, quota_breaker: quota_breaker, connection: conn
      )

      expect(custom_client.decide(input: input, questions: questions)).to eq(answers_payload)
      stubs.verify_stubbed_calls
    end

    it "raises sanitized DecisionError on non-200 HTTP without leaking API key or raw body" do
      stub_request(:post, endpoint)
        .to_return(status: 400, body: "Invalid key #{api_key} for parent@school.example.edu.au")

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError) do |err|
          expect(err.message).to include("400")
          expect(err.message).not_to include(api_key)
          expect(err.message).not_to include("parent@school.example.edu.au")
        end
    end

    it "raises sanitized DecisionError on 500 server error" do
      stub_request(:post, endpoint)
        .to_return(status: 500, body: "internal stack trace with secret PII")

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError) do |err|
          expect(err.message).to include("500")
          expect(err.message).not_to include("secret PII")
        end
    end

    it "includes safe Google RPC error.status from JSON error responses without leaking error.message" do
      body = {
        error: {
          code: 404,
          status: "NOT_FOUND",
          message: "models/gemini-decision-2 is not found for key #{api_key}"
        }
      }.to_json
      stub_request(:post, endpoint).to_return(status: 404, body: body)

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError) do |err|
          expect(err.message).to include("HTTP 404")
          expect(err.message).to include("NOT_FOUND")
          expect(err.message).not_to include(api_key)
          expect(err.message).not_to include("is not found")
        end
    end

    it "passes string input through without double-encoding" do
      raw_input = "Event summary text"
      stub = stub_request(:post, endpoint)
             .with do |req|
               body = JSON.parse(req.body)
               body["input"] == raw_input
             end
             .to_return(status: 200, body: success_body, headers: { "Content-Type" => "application/json" })

      client.decide(input: raw_input, questions: questions)
      expect(stub).to have_been_requested.once
    end

    it "includes safe error.type or error.code from JSON error responses when error.status is absent" do
      type_body = {
        error: { type: "invalid_request_error", message: "bad input #{api_key}" }
      }.to_json
      stub_request(:post, endpoint).to_return(status: 400, body: type_body)

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError) do |err|
          expect(err.message).to include("HTTP 400")
          expect(err.message).to include("invalid_request_error")
          expect(err.message).not_to include(api_key)
        end

      code_body = {
        error: { code: "INVALID_ARGUMENT", message: "bad input #{api_key}" }
      }.to_json
      stub_request(:post, endpoint).to_return(status: 400, body: code_body)

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError) do |err|
          expect(err.message).to include("HTTP 400")
          expect(err.message).to include("INVALID_ARGUMENT")
          expect(err.message).not_to include(api_key)
        end
    end

    it "raises DecisionError without calling the API when deadline is already exhausted" do
      now = 100.0
      timed = described_class.new(api_key: api_key, model: model, quota_breaker: quota_breaker,
                                  clock: -> { now })
      expect(quota_breaker).not_to receive(:consume!)

      expect { timed.decide(input: input, questions: questions, deadline: 50.0) }
        .to raise_error(SchoolBell::Extraction::DecisionError, /timed out/i)
      expect(WebMock).not_to have_requested(:post, endpoint)
    end

    it "clamps request timeouts when a future deadline is provided and ignores non-hash error bodies" do
      timed = described_class.new(api_key: api_key, model: model, quota_breaker: quota_breaker,
                                  clock: -> { 0.0 })
      stub = stub_request(:post, endpoint).to_return(status: 200, body: success_body)
      expect(timed.decide(input: input, questions: questions, deadline: 5.0)).to eq(answers_payload)
      expect(stub).to have_been_requested.once

      stub_request(:post, endpoint).to_return(status: 500, body: { error: "bad" }.to_json)
      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError, /HTTP 500/)
    end

    it "raises sanitized DecisionError (not ArgumentError) on invalid UTF-8 error status" do
      invalid_body = "{\"error\":{\"code\":400,\"status\":\"BAD\xFF\"}}".b
      stub_request(:post, endpoint).to_return(status: 400, body: invalid_body)

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError)
    end

    it "raises sanitized DecisionError on timeout" do
      stub_request(:post, endpoint).to_timeout

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError, /timed out/i)
    end

    it "raises sanitized DecisionError on non-timeout transport failure" do
      expect_transport_failure(error_class: SchoolBell::Extraction::DecisionError, endpoint: endpoint) do
        client.decide(input: input, questions: questions)
      end
    end

    it "raises sanitized DecisionError on malformed JSON response" do
      expect_malformed_json_error(error_class: SchoolBell::Extraction::DecisionError, endpoint: endpoint) do
        client.decide(input: input, questions: questions)
      end
    end

    it "raises sanitized DecisionError when response structure is invalid" do
      expect_invalid_structure_errors(
        error_class: SchoolBell::Extraction::DecisionError, endpoint: endpoint,
        bodies: ["null", "[]", "{}", '{"answers":"bad"}', '{"answers":[]}']
      ) { client.decide(input: input, questions: questions) }
    end

    it "propagates QuotaExceededError without making an HTTP call" do
      allow(quota_breaker).to receive(:consume!)
        .and_raise(SchoolBell::Ingestion::QuotaExceededError, "Daily Gemini quota exceeded")

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Ingestion::QuotaExceededError)
      expect(WebMock).not_to have_requested(:post, endpoint)
    end

    it "raises DecisionError without burning quota when the payload cannot be serialized (invalid UTF-8 input)" do
      bad_title = "Bad\xFFTitle".dup.force_encoding("UTF-8")
      expect(quota_breaker).not_to receive(:consume!)

      expect { client.decide(input: { title: bad_title }, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError)
      expect(WebMock).not_to have_requested(:post, endpoint)
    end

    it "raises DecisionError without burning quota when the payload contains a non-finite value" do
      expect(quota_breaker).not_to receive(:consume!)

      expect { client.decide(input: { score: Float::INFINITY }, questions: questions) }
        .to raise_error(SchoolBell::Extraction::DecisionError)
      expect(WebMock).not_to have_requested(:post, endpoint)
    end

    it "recomputes remaining budget after consume! and does not POST when the deadline passed during consume!" do
      now = 0.0
      clock = -> { now }
      allow(quota_breaker).to receive(:consume!) do
        now = 10.0
        1
      end
      timed = described_class.new(api_key: api_key, model: model, quota_breaker: quota_breaker, clock: clock)
      stub = stub_request(:post, endpoint).to_return(status: 200, body: success_body)

      expect { timed.decide(input: input, questions: questions, deadline: 5.0) }
        .to raise_error(SchoolBell::Extraction::DecisionError, /timed out/i)
      expect(quota_breaker).to have_received(:consume!).once
      expect(stub).not_to have_been_requested
    end

    it "propagates QuotaError without making an HTTP call" do
      allow(quota_breaker).to receive(:consume!)
        .and_raise(SchoolBell::Ingestion::QuotaError, "Firestore quota check failed")

      expect { client.decide(input: input, questions: questions) }
        .to raise_error(SchoolBell::Ingestion::QuotaError)
      expect(WebMock).not_to have_requested(:post, endpoint)
    end
  end
end
