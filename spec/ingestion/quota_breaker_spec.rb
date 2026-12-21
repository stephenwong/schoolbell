# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"

RSpec.describe SchoolBell::Ingestion::QuotaBreaker do
  let(:fixed_now) { Time.utc(2026, 12, 18, 10, 30, 0) }
  let(:clock) { -> { fixed_now } }
  let(:firestore) { double("FirestoreClient") }
  let(:doc_ref) { double("DocumentReference") }
  let(:tx) { double("Transaction") }
  let(:snapshot) { double("DocumentSnapshot") }
  let(:breaker) do
    described_class.new(
      firestore: firestore,
      max_daily_calls: 20,
      prefix: "test_",
      clock: clock
    )
  end

  before do
    allow(firestore).to receive(:doc).with("test_usage_counters/2026-12-18").and_return(doc_ref)
    allow(firestore).to receive(:transaction).and_yield(tx)
    allow(tx).to receive(:get).with(doc_ref).and_return(snapshot)
  end

  describe "#consume!" do
    it "initializes counter at 1 when document does not exist and sets 90-day expires_at TTL" do
      allow(snapshot).to receive(:exists?).and_return(false)

      expected_ttl = fixed_now + (90 * 86_400)
      expect(tx).to receive(:set).with(
        doc_ref,
        hash_including(
          gemini_calls: 1,
          date: "2026-12-18",
          expires_at: expected_ttl
        ),
        merge: true
      )

      expect(breaker.consume!).to eq(1)
    end

    it "increments counter when below max_daily_calls" do
      allow(snapshot).to receive(:exists?).and_return(true)
      allow(snapshot).to receive(:[]).with(:gemini_calls).and_return(19)

      expect(tx).to receive(:set).with(
        doc_ref,
        hash_including(gemini_calls: 20),
        merge: true
      )

      expect(breaker.consume!).to eq(20)
    end

    it "handles existing document with nil gemini_calls" do
      allow(snapshot).to receive(:exists?).and_return(true)
      allow(snapshot).to receive(:[]).with(:gemini_calls).and_return(nil)

      expect(tx).to receive(:set).with(
        doc_ref,
        hash_including(gemini_calls: 1),
        merge: true
      )

      expect(breaker.consume!).to eq(1)
    end

    it "raises QuotaExceededError when gemini_calls >= max_daily_calls" do
      allow(snapshot).to receive(:exists?).and_return(true)
      allow(snapshot).to receive(:[]).with(:gemini_calls).and_return(20)
      expect(tx).not_to receive(:set)

      expect { breaker.consume! }
        .to raise_error(SchoolBell::Ingestion::QuotaExceededError, /exceeded/i)
    end

    it "fails closed with QuotaError when Firestore transaction raises" do
      allow(firestore).to receive(:transaction).and_raise(StandardError, "Firestore unavailable")

      expect { breaker.consume! }
        .to raise_error(SchoolBell::Ingestion::QuotaError, /Firestore/i)
    end
  end

  describe "#consume! with calendar timezone" do
    it "buckets usage by the configured local calendar day instead of UTC" do
      sydney_now = Time.utc(2026, 12, 20, 14, 30, 0) # 2026-12-21 01:30 AEDT
      sydney_doc = double("DocumentReference")
      sydney_tx = double("Transaction")
      sydney_snapshot = double("DocumentSnapshot")
      sydney = described_class.new(
        firestore: firestore, max_daily_calls: 20, prefix: "test_",
        clock: -> { sydney_now }, timezone: "Australia/Sydney"
      )
      allow(firestore).to receive(:doc).with("test_usage_counters/2026-12-21").and_return(sydney_doc)
      allow(firestore).to receive(:transaction).and_yield(sydney_tx)
      allow(sydney_tx).to receive(:get).with(sydney_doc).and_return(sydney_snapshot)
      allow(sydney_snapshot).to receive(:exists?).and_return(false)
      expect(sydney_tx).to receive(:set).with(
        sydney_doc,
        hash_including(date: "2026-12-21", updated_at: sydney_now),
        merge: true
      )

      expect(sydney.consume!).to eq(1)
    end
  end
end
