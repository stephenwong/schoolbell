# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/usage_counter_store"

RSpec.describe SchoolBell::Store::UsageCounterStore do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
  let(:usage_counters) { described_class.new(client: fake_client, prefix: "staging_") }

  it "stores usage counter with 90-day expires_at TTL" do
    now = Time.utc(2026, 5, 1, 10, 0, 0)
    usage_counters.touch("2026-05-01", gemini_calls: 3, now: now)

    counter = usage_counters.get("2026-05-01")
    expect(counter[:date]).to eq("2026-05-01")
    expect(counter[:gemini_calls]).to eq(3)
    expect(counter[:expires_at]).to eq(now + (90 * 86_400))
  end

  it "returns nil when usage counter does not exist" do
    expect(usage_counters.get("2099-01-01")).to be_nil
  end
end
