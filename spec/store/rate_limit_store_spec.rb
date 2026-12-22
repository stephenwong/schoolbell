# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/rate_limit_store"

RSpec.describe SchoolBell::Store::RateLimitStore do
  include_context "fake firestore"

  # expires_in: -1 stamps an expires_at in the past, so the entry reads as expired.
  let(:already_expired_ttl) { -1 }
  let(:store_a) { described_class.new(client: fake_client, prefix: "custom_") }
  let(:store_b) { described_class.new(client: fake_client, prefix: "custom_") }
  let(:other_prefix_store) { described_class.new(client: fake_client, prefix: "other_") }

  it "shares counters and values across instances backed by the same Firestore client" do
    expect(store_a.increment("auth/ip:203.0.113.5", 1, expires_in: 60)).to eq(1)
    expect(store_b.increment("auth/ip:203.0.113.5", 2, expires_in: 60)).to eq(3)
    expect(store_a.read("auth/ip:203.0.113.5")).to eq(3)

    store_b.write("scanner:203.0.113.9", "banned", expires_in: 900)
    expect(store_a.read("scanner:203.0.113.9")).to eq("banned")
  end

  it "isolates entries by Firestore prefix" do
    store_a.increment("k", 1, expires_in: 60)

    expect(other_prefix_store.read("k")).to be_nil
    expect(other_prefix_store.increment("k", 1, expires_in: 60)).to eq(1)
    expect(store_a.read("k")).to eq(1)
  end

  it "round-trips Time values used by Fail2Ban bans" do
    banned_until = Time.now.utc + 900
    store_a.write("fail2ban:203.0.113.20", banned_until, expires_in: 900)

    expect(store_b.read("fail2ban:203.0.113.20").to_i).to eq(banned_until.to_i)
  end

  it "expires entries on read and resets them on the next increment from any instance" do
    store_a.write("exp", "old", expires_in: already_expired_ttl)
    store_b.write("exp-inc", 5, expires_in: already_expired_ttl)

    expect(store_b.read("exp")).to be_nil
    expect(store_b.increment("exp", 1, expires_in: 60)).to eq(1)
    expect(store_a.increment("exp-inc", 1, expires_in: 60)).to eq(1)
  end

  it "preserves a live entry's expiry when another instance increments it" do
    store_a.write("k", 1, expires_in: 60)
    # Raw document ids are the SHA256 hexdigest of the key (see RateLimitStore).
    doc_id = Digest::SHA256.hexdigest("k")
    original_expiry = store["custom_rate_limits"][doc_id][:expires_at]

    expect(store_b.increment("k", 1, expires_in: 3600)).to eq(2)
    expect(store["custom_rate_limits"][doc_id][:expires_at]).to eq(original_expiry)
  end

  it "keeps deliberate transactional increment semantics (ADR-017 acceptance for finding #45)" do
    results = Array.new(5) { store_a.increment("hot", 1, expires_in: 60) }
    expect(results).to eq([1, 2, 3, 4, 5])
    expect(store_b.read("hot")).to eq(5)
  end

  it "fails visibly when the backing client fails instead of silently degrading (ADR-017)" do
    allow(fake_client).to receive(:col).and_raise(StandardError, "firestore unavailable")

    expect { store_a.read("k") }.to raise_error(StandardError, "firestore unavailable")
    expect { store_a.increment("k", 1, expires_in: 60) }.to raise_error(StandardError, "firestore unavailable")
    expect { store_a.write("k", 1, expires_in: 60) }.to raise_error(StandardError, "firestore unavailable")
  end

  it "always stamps an expires_at so Firestore TTL can clean up documents" do
    store_a.write("perm", "forever")
    store_a.increment("cnt", 1)

    store["custom_rate_limits"].each_value do |doc|
      expect(doc[:expires_at]).to be_a(Time)
      expect(doc[:expires_at]).to be > Time.now.utc
    end
  end

  it "deletes individual keys and clears only its own prefixed collection" do
    store_a.write("k", "v", expires_in: 60)
    store_a.write("other", "v2", expires_in: 60)
    other_prefix_store.write("k", "kept", expires_in: 60)

    store_a.delete("k")
    expect(store_a.read("k")).to be_nil
    expect(store_a.read("other")).to eq("v2")

    store_a.clear
    expect(store_a.read("other")).to be_nil
    expect(other_prefix_store.read("k")).to eq("kept")
  end
end
