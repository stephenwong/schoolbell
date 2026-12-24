# frozen_string_literal: true

require "json"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/open_router_decisions_client"

RSpec.describe SchoolBell::Extraction::OpenRouterDecisionsClient do
  let(:endpoint) { "https://openrouter.ai/api/v1/decisions" }
  let(:quota_breaker) { instance_double(SchoolBell::Ingestion::QuotaBreaker, consume!: 1) }
  let(:logged) { [] }
  let(:logger) do
    double("logger").tap { |log| allow(log).to receive(:info) { |**fields| logged << fields } }
  end
  let(:client) do
    described_class.new(api_key: "test-secret-api-key", model: "google/gemini-decision-2",
                        quota_breaker: quota_breaker, logger: logger, clock: -> { 100.0 })
  end
  let(:input) { { new_events: [{ id: "e0", title: "Swimming Carnival" }] } }
  let(:questions) { { "e0_rel" => { "type" => "noul", "instructions" => "Is this a school event?" } } }
  let(:answers) { { "e0_rel" => { "type" => "noul", "noul" => 0.94 } } }

  def decide(**) = client.decide(input: input, questions: questions, **)

  def reply_with(status, body) = stub_request(:post, endpoint).to_return(status: status, body: body)

  it "asks the same questions as today's client, only of hosts that don't train on them" do
    reply_with(200, { provider: "Google", answers: answers, usage: { cost: 0.00004 } }.to_json)

    expect(decide(deadline: 140.0)).to eq(answers)
    expect(
      a_request(:post, endpoint).with(
        headers: { "Authorization" => "Bearer test-secret-api-key" },
        body: { model: "google/gemini-decision-2", state: JSON.generate(input), questions: questions,
                provider: { data_collection: "deny" } }
      )
    ).to have_been_made.once
    expect(quota_breaker).to have_received(:consume!).once
    expect(logged).to contain_exactly(include(event: "ai_call", outcome: "ok", host: "Google", cost_usd: 0.00004))
    expect(logged.to_s).not_to include("Swimming")
  end

  it "raises the error that makes the app fall back to its own rules, without trying again" do
    { 401 => { error: { message: "test-secret-api-key" } }.to_json, 500 => "broken" }.each do |status, body|
      WebMock.reset_executed_requests!
      reply_with(status, body)
      expect { decide }.to raise_error(SchoolBell::Extraction::DecisionError) { |error|
        expect(error.message).to eq("Decisions request failed (HTTP #{status})")
      }
      expect(a_request(:post, endpoint)).to have_been_made.once
    end
    ["nope", "[]", "{}", { answers: [] }.to_json, { error: { code: 503 } }.to_json].each do |body|
      reply_with(200, body)
      expect { decide }.to raise_error(SchoolBell::Extraction::DecisionError), body
    end
    stub_request(:post, endpoint).to_timeout
    expect { decide }.to raise_error(SchoolBell::Extraction::DecisionError, "Decisions request timed out")
    stub_request(:post, endpoint).to_raise(Faraday::ConnectionFailed.new("secret host"))
    expect { decide }.to raise_error(SchoolBell::Extraction::DecisionError,
                                     "Decisions transport error: Faraday::ConnectionFailed")
  end

  it "uses none of the daily limit when it can't send anything" do
    expect { decide(deadline: 99.0) }.to raise_error(SchoolBell::Extraction::DecisionError, /timed out/)
    expect { client.decide(input: { title: "\xFF" }, questions: questions) }
      .to raise_error(SchoolBell::Extraction::DecisionError, /serialization/)
    expect(quota_breaker).not_to have_received(:consume!)
  end

  it "sends nothing when counting the call used up the time" do
    now = 0.0
    allow(quota_breaker).to receive(:consume!) { now = 20.0 }
    scorer = described_class.new(api_key: "k", model: "m", quota_breaker: quota_breaker, clock: -> { now })

    expect { scorer.decide(input: "text", questions: {}, deadline: 10.0) }
      .to raise_error(SchoolBell::Extraction::DecisionError, /timed out/)
    expect(a_request(:any, //)).not_to have_been_made
  end
end
