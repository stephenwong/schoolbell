# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/usage_counter_store"

RSpec.describe SchoolBell::Store::UsageCounterStore do
  include_context "fake firestore"
  let(:usage_counters) { described_class.new(client: fake_client, prefix: "custom_") }
  let(:now) { Time.utc(2026, 5, 1, 10, 0, 0) }

  it "stores counters with a 90-day TTL on increment" do
    expect(usage_counters.increment_bounded!("2026-05-01", max_calls: 20, now: now)).to eq(1)
    expect(store.dig("custom_usage_counters", "2026-05-01")).to eq(
      gemini_calls: 1, date: "2026-05-01", expires_at: now + (90 * 86_400), updated_at: now
    )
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
