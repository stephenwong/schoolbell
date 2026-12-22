# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/usage_counter_store"

RSpec.describe SchoolBell::Store::UsageCounterStore do
  include_context "fake firestore"
  let(:usage_counters) { described_class.new(client: fake_client, prefix: "custom_") }
  let(:now) { Time.utc(2026, 5, 1, 10, 0, 0) }

  it "names its collection usage_counters" do
    expect(described_class::COLLECTION).to eq("usage_counters")
  end

  it "pins TTL_SECONDS to 90 days" do
    expect(described_class::TTL_SECONDS).to eq(90 * 86_400)
  end

  it "builds counter payloads with gemini_calls, date, expires_at and updated_at" do
    expect(described_class.counter_payload(3, "2026-05-01", now)).to eq(
      gemini_calls: 3, date: "2026-05-01", expires_at: now + described_class::TTL_SECONDS, updated_at: now
    )
  end

  it "stores counters with a TTL on increment" do
    expect(usage_counters.increment_bounded!("2026-05-01", max_calls: 20, now: now)).to eq(1)
    counter = store.dig("custom_usage_counters", "2026-05-01")
    expect(counter[:date]).to eq("2026-05-01")
    expect(counter[:gemini_calls]).to eq(1)
    expect(counter[:expires_at]).to eq(now + described_class::TTL_SECONDS)
  end

  it "increments existing counters and treats nil counts as zero" do
    store["custom_usage_counters"] = {
      "2026-05-01" => { gemini_calls: 19 },
      "2026-05-02" => { gemini_calls: nil }
    }

    expect(usage_counters.increment_bounded!("2026-05-01", max_calls: 20, now: now)).to eq(20)
    expect(store.dig("custom_usage_counters", "2026-05-01", :gemini_calls)).to eq(20)
    expect(usage_counters.increment_bounded!("2026-05-02", max_calls: 20, now: now)).to eq(1)
  end

  it "raises at the cap without writing and reports the current count" do
    store["custom_usage_counters"] = { "2026-05-01" => { gemini_calls: 20 } }

    expect { usage_counters.increment_bounded!("2026-05-01", max_calls: 20, now: now) }
      .to raise_error(described_class::LimitExceededError) do |error|
        expect(error.current_calls).to eq(20)
        expect(error.max_calls).to eq(20)
      end
    expect(store.dig("custom_usage_counters", "2026-05-01")).to eq(gemini_calls: 20)
  end
end
