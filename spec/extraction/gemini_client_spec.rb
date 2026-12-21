# frozen_string_literal: true

require "base64"
require "json"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/gemini_client"
require_relative "../support/gemini_http_client"

RSpec.describe SchoolBell::Extraction::GeminiClient do
  include GeminiHttpClientSpecHelpers

  let(:api_key) { "test-secret-api-key" }
  let(:model) { "gemini-3.5-flash-lite" }
  let(:endpoint) { "https://generativelanguage.googleapis.com/v1beta/models/#{model}:generateContent" }
  let(:quota_breaker) { instance_double(SchoolBell::Ingestion::QuotaBreaker) }
  let(:client) { described_class.new(api_key: api_key, model: model, quota_breaker: quota_breaker) }
  let(:newsletter_text) { "Term 4 Week 3\nSport\nSwimming Carnival 9am-2pm on 10 Nov" }
  it "instructs the model to emit newsletter_date only for a full printed publication date" do
    prompt = described_class::EXTRACTION_PROMPT
    expect(prompt).to include("newsletter_date")
    expect(prompt).to include("null")
    expect(prompt).to match(/never (derive|infer).*newsletter_date|newsletter_date.*never (derive|infer)/i)
    expect(prompt).to match(%r{term/week|yearless}i)
  end

  let(:extracted_payload) do
    {
      "newsletter_title" => "Term 4 Week 3",
      "events" => [
        {
          "title" => "Swimming Carnival",
          "start_date" => "2026-11-10",
          "end_date" => nil,
          "start_time" => "09:00",
          "end_time" => "14:00",
          "all_day" => false,
          "year_groups" => ["Year 3", "Year 4"],
          "location" => "Aquatic Centre",
          "action_required" => nil,
          "deadline" => nil,
          "confidence" => 0.95,
          "source_quote" => "Swimming Carnival 9am-2pm",
          "section_name" => "Sport"
        }
      ]
    }
  end
  let(:gemini_success_body) do
    {
      "candidates" => [
        {
          "content" => {
            "parts" => [
              { "text" => JSON.generate(extracted_payload) }
            ]
          }
        }
      ]
    }.to_json
  end

  before do
    WebMock.disable_net_connect!
    allow(quota_breaker).to receive(:consume!).and_return(1)
  end

  describe "#extract" do
    it "sends POST with x-goog-api-key header, newsletter text part, and responseSchema (never ?key=)" do
      stub = stub_request(:post, endpoint)
             .with(
               headers: {
                 "Content-Type" => "application/json",
                 "x-goog-api-key" => api_key
               }
             ) do |req|
               body = JSON.parse(req.body)
               sys_inst = body.dig("systemInstruction", "parts", 0, "text")
               parts = body.dig("contents", 0, "parts")
               gen_cfg = body["generationConfig"]
               req.uri.query.nil? &&
                 sys_inst == SchoolBell::Extraction::GeminiClient::EXTRACTION_PROMPT &&
                 parts.none? { |p| p["text"].to_s.include?(SchoolBell::Extraction::GeminiClient::EXTRACTION_PROMPT) } &&
                 parts.none? { |p| p.key?("inline_data") } &&
                 parts.any? { |p| p["text"].to_s.include?(newsletter_text) } &&
                 parts.any? { |p| p["text"].to_s.include?("Current date: #{Date.today.iso8601}") } &&
                 gen_cfg["responseMimeType"] == "application/json" &&
                 gen_cfg["responseSchema"] == SchoolBell::Extraction::Schema::RESPONSE_SCHEMA
             end
             .to_return(status: 200, body: gemini_success_body, headers: { "Content-Type" => "application/json" })

      expect(quota_breaker).to receive(:consume!).once
      result = client.extract(newsletter_text)

      expect(stub).to have_been_requested.once
      expect(result).to eq(extracted_payload)
    end

    it "attaches candidate flyer images as base64 inline_data parts when provided" do
      img_bytes = "fake-webp-flyer".b
      stub = stub_request(:post, endpoint)
             .with do |req|
               body = JSON.parse(req.body)
               parts = body.dig("contents", 0, "parts")
               img_part = parts.find { |p| p.key?("inline_data") }
               img_part &&
                 img_part.dig("inline_data", "mime_type") == "image/webp" &&
                 img_part.dig("inline_data", "data") == Base64.strict_encode64(img_bytes)
             end
             .to_return(status: 200, body: gemini_success_body, headers: { "Content-Type" => "application/json" })

      result = client.extract(newsletter_text, images: [{ mime_type: "image/webp", data: img_bytes }])
      expect(stub).to have_been_requested.once
      expect(result).to eq(extracted_payload)
    end

    it "calls quota_breaker.consume! before each attempt and retries once on 429" do
      stub = stub_request(:post, endpoint)
             .to_return(status: 429, body: '{"error":"rate limit"}')
             .then
             .to_return(status: 200, body: gemini_success_body)

      expect(quota_breaker).to receive(:consume!).twice
      result = client.extract(newsletter_text)

      expect(stub).to have_been_requested.twice
      expect(result).to eq(extracted_payload)
    end

    it "retries once on 5xx and raises ExtractionError if second attempt also fails" do
      stub = stub_request(:post, endpoint)
             .to_return(status: 503, body: "sensitive internal stack trace PII")
             .then
             .to_return(status: 500, body: "another sensitive body")

      expect(quota_breaker).to receive(:consume!).twice

      expect { client.extract(newsletter_text) }.to raise_error(SchoolBell::Extraction::ExtractionError) do |err|
        expect(err.message).to include("500")
        expect(err.message).not_to include("sensitive")
      end
      expect(stub).to have_been_requested.twice
    end

    it "retries once on timeout and succeeds on second attempt" do
      stub = stub_request(:post, endpoint)
             .to_timeout
             .then
             .to_return(status: 200, body: gemini_success_body)

      expect(quota_breaker).to receive(:consume!).twice
      result = client.extract(newsletter_text)

      expect(stub).to have_been_requested.twice
      expect(result).to eq(extracted_payload)
    end

    it "raises ExtractionError when both attempts time out" do
      stub = stub_request(:post, endpoint).to_timeout

      expect(quota_breaker).to receive(:consume!).twice
      expect { client.extract(newsletter_text) }
        .to raise_error(SchoolBell::Extraction::ExtractionError, /timed out/i)
      expect(stub).to have_been_requested.twice
    end

    it "never retries non-429 4xx errors and does not leak raw response body" do
      stub = stub_request(:post, endpoint)
             .to_return(status: 400, body: "API key test-secret-api-key invalid for user@school.edu")

      expect(quota_breaker).to receive(:consume!).once
      expect { client.extract(newsletter_text) }.to raise_error(SchoolBell::Extraction::ExtractionError) do |err|
        expect(err.message).to include("400")
        expect(err.message).not_to include("user@school.edu")
        expect(err.message).not_to include(api_key)
      end
      expect(stub).to have_been_requested.once
    end

    it "raises sanitized ExtractionError on malformed JSON response" do
      expect_malformed_json_error(error_class: SchoolBell::Extraction::ExtractionError, endpoint: endpoint) do
        client.extract(newsletter_text)
      end
    end

    it "raises sanitized ExtractionError when candidates text is missing" do
      expect_invalid_structure_errors(
        error_class: SchoolBell::Extraction::ExtractionError, endpoint: endpoint,
        bodies: [{ "candidates" => [] }.to_json]
      ) { client.extract(newsletter_text) }
    end

    it "raises sanitized ExtractionError when HTTP 200 JSON has unexpected root or node types" do
      expect_invalid_structure_errors(
        error_class: SchoolBell::Extraction::ExtractionError, endpoint: endpoint,
        bodies: ["null", "[]", '{"candidates":"bad"}', '{"candidates":[{"content":{"parts":[{"text":123}]}}]}']
      ) { client.extract(newsletter_text) }
    end

    it "raises sanitized ExtractionError on non-timeout transport failure" do
      expect_transport_failure(error_class: SchoolBell::Extraction::ExtractionError, endpoint: endpoint) do
        client.extract(newsletter_text)
      end
    end

    it "propagates QuotaExceededError without making an HTTP call" do
      allow(quota_breaker).to receive(:consume!)
        .and_raise(SchoolBell::Ingestion::QuotaExceededError, "Daily Gemini quota exceeded")

      expect { client.extract(newsletter_text) }
        .to raise_error(SchoolBell::Ingestion::QuotaExceededError)
      expect(WebMock).not_to have_requested(:post, endpoint)
    end
  end

  it "skips retry and extra quota consumption when the ingestion deadline cannot fit another attempt" do
    now = 0.0
    clock = -> { now }
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post("/v1beta/models/#{model}:generateContent") do |_env|
        now = 50.0
        raise Faraday::TimeoutError, "timeout"
      end
    end
    conn = Faraday.new(url: described_class::BASE_URL) { |f| f.adapter :test, stubs }
    timed = described_class.new(api_key: api_key, model: model, quota_breaker: quota_breaker,
                                connection: conn, clock: clock)

    expect(quota_breaker).to receive(:consume!).once
    expect { timed.extract(newsletter_text, deadline: 50.0) }
      .to raise_error(SchoolBell::Extraction::ExtractionError, /timed out/i)
  end

  describe "EXTRACTION_PROMPT" do
    subject(:prompt) { described_class::EXTRACTION_PROMPT }

    it "instructs extraction of recurring weekly student routines separately from one-off events" do
      expect(prompt).to match(/routines/i)
      expect(prompt).to match(/days_of_week|MO.*FR/i)
      expect(prompt).to match(/canteen/i)
      expect(prompt).to match(/volunteer/i)
      expect(prompt).to match(/advertisements/i)
    end
  end
end
