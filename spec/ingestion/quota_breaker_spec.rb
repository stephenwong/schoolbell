# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/usage_counter_store"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/security/log_redactor"

RSpec.describe SchoolBell::Ingestion::QuotaBreaker do
  let(:fixed_now) { Time.utc(2026, 12, 18, 10, 30, 0) }
  let(:date_key) { fixed_now.strftime("%Y-%m-%d") }
  let(:clock) { -> { fixed_now } }
  let(:store) { {} }
  let(:client) { FakeFirestore::Client.new(store) }
  let(:usage_counters) { SchoolBell::Store::UsageCounterStore.new(client: client, prefix: "test_") }
  let(:breaker) do
    described_class.new(
      usage_counter_store: usage_counters,
      max_daily_calls: 20,
      clock: clock
    )
  end

  def stub_usage_doc(key: date_key, gemini_calls: nil)
    store["test_usage_counters"] = { key => { gemini_calls: gemini_calls } }
  end

  describe "#consume!" do
    it "initializes counter at 1 with 90-day expires_at TTL" do
      expected_ttl = fixed_now + (90 * 86_400)

      expect(breaker.consume!).to eq(1)
      expect(store.dig("test_usage_counters", date_key)).to include(
        gemini_calls: 1,
        date: date_key,
        expires_at: expected_ttl,
        updated_at: fixed_now
      )
    end

    it "increments counter when below max_daily_calls" do
      stub_usage_doc(gemini_calls: 19)

      expect(breaker.consume!).to eq(20)
      expect(store.dig("test_usage_counters", date_key, :gemini_calls)).to eq(20)
    end

    it "handles existing document with nil gemini_calls" do
      stub_usage_doc(gemini_calls: nil)

      expect(breaker.consume!).to eq(1)
      expect(store.dig("test_usage_counters", date_key, :gemini_calls)).to eq(1)
    end

    # ADR-007 lists this event as one to be alerted on.
    it "logs quota_exceeded once the daily limit is reached, and not before" do
      out = StringIO.new
      breaker = described_class.new(usage_counter_store: usage_counters, max_daily_calls: 1, clock: clock,
                                    logger: SchoolBell::Security::LogRedactor.new(io: out))

      breaker.consume!
      expect(out.string).to be_empty

      expect { breaker.consume! }.to raise_error(SchoolBell::Ingestion::QuotaExceededError)
      expect(JSON.parse(out.string)).to include("severity" => "WARNING", "event" => "quota_exceeded",
                                                "current_calls" => 1, "max_calls" => 1)
    end

    it "raises QuotaExceededError when gemini_calls >= max_daily_calls without writing" do
      stub_usage_doc(gemini_calls: 20)

      expect { breaker.consume! }
        .to raise_error(SchoolBell::Ingestion::QuotaExceededError, /exceeded/i)
      expect(store.dig("test_usage_counters", date_key, :gemini_calls)).to eq(20)
    end

    it "fails closed with QuotaError when store transaction raises" do
      allow(client).to receive(:transaction).and_raise(StandardError, "Firestore unavailable")

      expect { breaker.consume! }
        .to raise_error(SchoolBell::Ingestion::QuotaError, /quota check/i)
    end
  end

  describe "#consume! with calendar timezone" do
    it "buckets usage by the configured local calendar day instead of UTC" do
      sydney_now = Time.utc(2026, 12, 20, 14, 30, 0) # 2026-12-21 01:30 AEDT
      sydney = described_class.new(
        usage_counter_store: usage_counters, max_daily_calls: 20,
        clock: -> { sydney_now }, timezone: "Australia/Sydney"
      )

      expect(sydney.consume!).to eq(1)
      expect(store.dig("test_usage_counters", "2026-12-21")).to include(
        date: "2026-12-21", updated_at: sydney_now
      )
    end
  end

  it "keeps neutral quota error aliases compatible" do
    expect(SchoolBell::Ingestion::QuotaError).to eq(SchoolBell::QuotaErrors::QuotaError)
    expect(SchoolBell::Ingestion::QuotaExceededError).to be < SchoolBell::Ingestion::QuotaError
  end
end
