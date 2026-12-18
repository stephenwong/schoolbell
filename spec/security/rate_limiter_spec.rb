# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/rate_limiter"

RSpec.describe SchoolBell::Security::RateLimiter do
  describe SchoolBell::Security::MemoryStore do
    let(:store) { described_class.new }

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
      store.write("exp", "old", expires_in: -1)

      expect(store.read("exp")).to be_nil
      expect(store.increment("exp", 1, expires_in: 60)).to eq(1)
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

    it "prunes expired keys on subsequent writes and increments so memory does not leak" do
      store.increment("stale-bucket", 1, expires_in: -1)
      store.write("stale-write", "x", expires_in: -1)
      store.increment("fresh-bucket", 1, expires_in: 60)

      expect(store.instance_variable_get(:@data).keys).to eq(["fresh-bucket"])
    end
  end

  describe ".client_ip" do
    it "trusts only the rightmost IP from X-Forwarded-For or falls back to req.ip" do
      req_with_xff = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "1.2.3.4, 203.0.113.9" },
        ip: "10.0.0.1"
      )
      expect(described_class.client_ip(req_with_xff)).to eq("203.0.113.9")

      req_empty_xff = instance_double(Rack::Request, env: { "HTTP_X_FORWARDED_FOR" => " , " }, ip: "10.0.0.2")
      expect(described_class.client_ip(req_empty_xff)).to eq("10.0.0.2")

      req_without_xff = instance_double(Rack::Request, env: {}, ip: "10.0.0.1")
      expect(described_class.client_ip(req_without_xff)).to eq("10.0.0.1")
    end
  end

  describe ".configure!" do
    include Rack::Test::Methods

    let(:inner_app) { ->(_env) { [200, { "content-type" => "text/plain" }, ["ok"]] } }
    let(:app) { Rack::Attack.new(inner_app) }

    around do |example|
      previous_store = Rack::Attack.cache.store
      example.run
    ensure
      Rack::Attack.cache.store.clear if Rack::Attack.cache.store.respond_to?(:clear)
      Rack::Attack.throttles.clear
      Rack::Attack.cache.store = previous_store
    end

    before do
      described_class.configure!
    end

    it "throttles /auth requests after 20 hits" do
      20.times do
        get "/auth/login", {}, { "REMOTE_ADDR" => "203.0.113.5" }
        expect(last_response.status).to eq(200)
      end

      get "/auth/login", {}, { "REMOTE_ADDR" => "203.0.113.5" }
      expect(last_response.status).to eq(429)
    end

    it "throttles /admin/sources POST requests after 30 hits" do
      30.times do
        post "/admin/sources/fetch", {}, { "REMOTE_ADDR" => "203.0.113.6" }
        expect(last_response.status).to eq(200)
      end

      post "/admin/sources/fetch", {}, { "REMOTE_ADDR" => "203.0.113.6" }
      expect(last_response.status).to eq(429)
    end

    it "does not throttle /admin/sources GET requests" do
      get "/admin/sources", {}, { "REMOTE_ADDR" => "203.0.113.6" }
      expect(last_response.status).to eq(200)
    end
  end
end
