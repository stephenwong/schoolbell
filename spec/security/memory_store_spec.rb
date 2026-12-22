# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/memory_store"

RSpec.describe SchoolBell::Security::MemoryStore do
  let(:store) { described_class.new }
  let(:expired_ttl) { -1 }

  def stored_keys
    store.instance_variable_get(:@data).keys
  end

  def force_prune_due!
    store.instance_variable_set(:@last_prune_at, Time.now.to_f - (described_class::PRUNE_INTERVAL + 1))
  end

  def reset_prune_clock!
    store.instance_variable_set(:@last_prune_at, Time.now.to_f)
  end

  def fill_to_cap(count)
    (1..count).each { |i| store.write("k#{i}", i) }
  end

  it "returns nil for missing keys" do
    expect(store.read("missing")).to be_nil
  end

  it "writes and reads keys with and without expiration" do
    store.write("k", "v", expires_in: 60)
    store.write("perm", "forever")

    expect(store.read("k")).to eq("v")
    expect(store.read("perm")).to eq("forever")
  end

  it "increments counters with and without expiration" do
    expect(store.increment("cnt", 1, expires_in: 60)).to eq(1)
    expect(store.increment("cnt", 2, expires_in: 60)).to eq(3)
    expect(store.increment("no_ttl", 1)).to eq(1)
    expect(store.increment("no_ttl", 1)).to eq(2)
  end

  it "expires stale entries on read and resets them on subsequent increment" do
    store.write("exp", "old", expires_in: expired_ttl)

    expect(store.read("exp")).to be_nil
    expect(store.increment("exp", 1, expires_in: 60)).to eq(1)
  end

  it "resets expired entries directly inside increment before prune runs" do
    store.increment("exp-inc", 5, expires_in: expired_ttl)

    expect(store.increment("exp-inc", 1, expires_in: 60)).to eq(1)
  end

  it "preserves FIFO position and cap when incrementing an expired present key" do
    stub_const("#{described_class}::MAX_ENTRIES", 3)
    store.write("k1", 1)
    store.increment("exp", 99, expires_in: expired_ttl)
    store.write("k3", 3)

    expect(store.increment("exp", 5, expires_in: 60)).to eq(5)
    expect(stored_keys).to eq(%w[k1 exp k3])
    expect(store.read("k1")).to eq(1)
    expect(store.read("k3")).to eq(3)
  end

  it "deletes individual keys and clears all keys" do
    store.write("k", "v", expires_in: 60)
    store.write("other", "v2", expires_in: 60)

    store.delete("k")
    expect(store.read("k")).to be_nil
    expect(store.read("other")).to eq("v2")

    store.clear
    expect(store.read("other")).to be_nil
  end

  it "prunes expired keys after the prune interval so memory does not leak" do
    store.increment("stale-bucket", 1, expires_in: expired_ttl)
    store.write("stale-write", "x", expires_in: expired_ttl)
    force_prune_due!
    store.increment("fresh-bucket", 1, expires_in: 60)

    expect(stored_keys).to eq(["fresh-bucket"])
  end

  it "caps the store at MAX_ENTRIES by evicting the oldest entry" do
    stub_const("#{described_class}::MAX_ENTRIES", 3)
    fill_to_cap(3)
    store.write("k4", 4)

    expect(store.read("k1")).to be_nil
    expect(store.read("k4")).to eq(4)
  end

  it "does not scan all entries on every write once at cap within the prune interval" do
    stub_const("#{described_class}::MAX_ENTRIES", 3)
    fill_to_cap(3)
    reset_prune_clock!
    expect(store).not_to receive(:expired?)

    store.write("k4", 4)
    expect(stored_keys).to eq(%w[k2 k3 k4])
  end
end
