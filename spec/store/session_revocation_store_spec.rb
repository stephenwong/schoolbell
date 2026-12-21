# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/session_revocation_store"

RSpec.describe SchoolBell::Store::SessionRevocationStore do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
  let(:revocations) { described_class.new(client: fake_client, prefix: "test_") }

  describe "#min_version" do
    it "returns 0 when no revocation document exists" do
      expect(revocations.min_version("sub-1")).to eq(0)
    end

    it "caches the result for CACHE_TTL_SECONDS" do
      revocations.bump!("sub-1")
      expect(revocations.min_version("sub-1")).to eq(1)

      # Mutate backing store directly; cached value should still be returned within 5s
      store["test_session_revocations"]["sub-1"][:min_version] = 9
      expect(revocations.min_version("sub-1")).to eq(1)

      # After TTL expires, fresh value is read from Firestore
      future = Time.now.utc + described_class::CACHE_TTL_SECONDS + 1
      expect(revocations.min_version("sub-1", now: future)).to eq(9)
    end
  end

  describe "fresh reads across instances" do
    it "bypasses the local cache when fresh: true while preserving the documented cached window" do
      other = described_class.new(client: fake_client, prefix: "test_")
      expect(revocations.min_version("sub-1")).to eq(0)

      other.bump!("sub-1")
      expect(revocations.min_version("sub-1")).to eq(0)
      expect(revocations.min_version("sub-1", fresh: true)).to eq(1)
    end
  end

  describe "#bump!" do
    it "atomically increments min_version, sets updated_at and expires_at, and invalidates cache" do
      now = Time.utc(2026, 5, 1, 12, 0, 0)
      expect(revocations.min_version("sub-1", now: now)).to eq(0)

      first = revocations.bump!("sub-1", now: now)
      expect(first).to eq(1)
      expect(revocations.min_version("sub-1", now: now)).to eq(1)

      doc = store.dig("test_session_revocations", "sub-1")
      expect(doc[:min_version]).to eq(1)
      expect(doc[:updated_at]).to eq(now)
      expect(doc[:expires_at]).to eq(now + described_class::TTL_SECONDS)

      second = revocations.bump!("sub-1", now: now + 10)
      expect(second).to eq(2)
      expect(revocations.min_version("sub-1", now: now + 10)).to eq(2)
    end

    it "does not repopulate cache with a stale version when bump! runs during a cache-miss read" do
      now = Time.utc(2026, 5, 1, 12, 0, 0)
      allow(revocations).to receive(:fetch_record) do |_collection, key|
        revocations.bump!(key, now: now)
        0
      end

      expect(revocations.min_version("sub-race", now: now)).to eq(0)
      allow(revocations).to receive(:fetch_record).and_call_original
      expect(revocations.min_version("sub-race", now: now)).to eq(1)
    end
  end

  describe "cache bounding" do
    it "evicts the oldest entry when cache reaches MAX_CACHE_ENTRIES" do
      now = Time.utc(2026, 5, 1, 12, 0, 0)
      (described_class::MAX_CACHE_ENTRIES + 5).times do |i|
        revocations.min_version("sub-#{i}", now: now)
      end

      cache = revocations.instance_variable_get(:@cache)
      expect(cache.size).to eq(described_class::MAX_CACHE_ENTRIES)
      expect(cache.key?("sub-0")).to be(false)
    end
  end
end
