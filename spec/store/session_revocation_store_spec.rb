# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/session_revocation_store"

RSpec.describe SchoolBell::Store::SessionRevocationStore do
  include_context "fake firestore"
  let(:revocations) { described_class.new(client: fake_client, prefix: "test_") }
  let(:now) { Time.utc(2026, 5, 1, 12, 0, 0) }
  let(:future) { now + described_class::CACHE_TTL_SECONDS + 1 }

  # Stubs fetch_record so a bump! lands mid-read: mode :first rebumps only on
  # the first fetch (later fetches return the stored version), while mode
  # :every rebumps on every fetch and always returns the stale 0.
  def stub_race_on_fetch(counter, mode:)
    allow(revocations).to receive(:fetch_record) do |_collection, key|
      counter[:fetches] += 1
      rebumped = mode == :every || counter[:fetches] == 1
      revocations.bump!(key, now: now) if rebumped
      rebumped ? 0 : (store.dig("test_session_revocations", key, :min_version) || 0)
    end
  end

  describe "#min_version" do
    it "returns 0 when no revocation document exists" do
      expect(revocations.min_version("sub-1", now: now)).to eq(0)
    end

    it "caches the result for CACHE_TTL_SECONDS" do
      bumped = revocations.bump!("sub-1", now: now)
      expect(revocations.min_version("sub-1", now: now)).to eq(bumped)

      # Mutate backing store directly; cached value should still be returned within the TTL
      store["test_session_revocations"]["sub-1"][:min_version] = 9
      expect(revocations.min_version("sub-1", now: now)).to eq(bumped)

      # After TTL expires, fresh value is read from Firestore
      expect(revocations.min_version("sub-1", now: future)).to eq(9)
    end
  end

  describe "fresh reads across instances" do
    it "bypasses the local cache when fresh: true while preserving the documented cached window" do
      other = described_class.new(client: fake_client, prefix: "test_")
      expect(revocations.min_version("sub-1", now: now)).to eq(0)

      bumped = other.bump!("sub-1", now: now)
      expect(revocations.min_version("sub-1", now: now)).to eq(0)
      expect(revocations.min_version("sub-1", now: now, fresh: true)).to eq(bumped)
    end
  end

  describe "#bump!" do
    it "atomically raises min_version, sets updated_at and expires_at, and invalidates cache" do
      expect(revocations.min_version("sub-1", now: now)).to eq(0)

      first = revocations.bump!("sub-1", now: now)
      expect(first).to eq(now.to_i)
      expect(revocations.min_version("sub-1", now: now)).to eq(first)

      doc = store.dig("test_session_revocations", "sub-1")
      expect(doc[:min_version]).to eq(first)
      expect(doc[:updated_at]).to eq(now)
      expect(doc[:expires_at]).to eq(now + described_class::TTL_SECONDS)

      second = revocations.bump!("sub-1", now: now)
      expect(second).to eq(first + 1)
      expect(revocations.min_version("sub-1", now: now)).to eq(second)
    end

    it "stays above every earlier version after Firestore has deleted the last record" do
      earlier = revocations.bump!("sub-1", now: now)
      store["test_session_revocations"].delete("sub-1")

      expect(revocations.bump!("sub-1", now: now + described_class::TTL_SECONDS + 1)).to be > earlier
    end

    it "re-reads once when bump! runs during a cache-miss read and returns the bumped version" do
      counter = { fetches: 0 }
      stub_race_on_fetch(counter, mode: :first)

      expect(revocations.min_version("sub-race", now: now)).to eq(now.to_i)
      allow(revocations).to receive(:fetch_record).and_call_original
      expect(revocations.min_version("sub-race", now: now)).to eq(now.to_i)
    end

    it "bounds re-reads when the epoch changes on every fetch and returns the last fetched version" do
      counter = { fetches: 0 }
      stub_race_on_fetch(counter, mode: :every)

      expect(revocations.min_version("sub-race-loop", now: now)).to eq(0)
      expect(counter[:fetches]).to eq(described_class::MAX_FETCH_ATTEMPTS)
    end
  end

  describe "cache bounding" do
    it "evicts the oldest entry when cache reaches MAX_CACHE_ENTRIES" do
      store["test_session_revocations"] = {}
      total = described_class::MAX_CACHE_ENTRIES + 5
      total.times do |i|
        store["test_session_revocations"]["sub-#{i}"] = { min_version: i + 1 }
        expect(revocations.min_version("sub-#{i}", now: now)).to eq(i + 1)
      end

      evicted_key = "sub-0"
      retained_key = "sub-#{total - 1}"
      # Probe: rewrite both keys to 99 in the backing store. Reading the
      # evicted key re-reads (99), while the retained key still serves its
      # cached value (total), proving only the oldest entry was evicted.
      store["test_session_revocations"][evicted_key][:min_version] = 99
      store["test_session_revocations"][retained_key][:min_version] = 99

      expect(revocations.min_version(evicted_key, now: now)).to eq(99)
      expect(revocations.min_version(retained_key, now: now)).to eq(total)
    end
  end
end
