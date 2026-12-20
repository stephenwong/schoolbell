# frozen_string_literal: true

require "spec_helper"
require "logger"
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

    it "resets expired entries directly inside increment before prune runs" do
      store.increment("exp-inc", 5, expires_in: -1)

      expect(store.increment("exp-inc", 1, expires_in: 60)).to eq(1)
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
      store.increment("stale-bucket", 1, expires_in: -1)
      store.write("stale-write", "x", expires_in: -1)
      store.instance_variable_set(:@last_prune_at, Time.now.to_f - 11)
      store.increment("fresh-bucket", 1, expires_in: 60)

      expect(store.instance_variable_get(:@data).keys).to eq(["fresh-bucket"])
    end

    it "caps the store at MAX_ENTRIES by evicting the oldest entry" do
      stub_const("#{described_class}::MAX_ENTRIES", 3)
      store.write("k1", 1)
      store.write("k2", 2)
      store.write("k3", 3)
      store.write("k4", 4)

      expect(store.read("k1")).to be_nil
      expect(store.read("k4")).to eq(4)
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

    it "extracts the IP at trusted_hops from the right or falls back to the first IP" do
      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.9, 10.0.0.1" },
        ip: "127.0.0.1"
      )
      expect(described_class.client_ip(req, trusted_hops: 1)).to eq("10.0.0.1")
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("203.0.113.9")
      expect(described_class.client_ip(req, trusted_hops: 5)).to eq("198.51.100.1")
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

    it "throttles /newsletters POST requests after 30 hits" do
      30.times do
        post "/newsletters/fetch", {}, { "REMOTE_ADDR" => "203.0.113.6" }
        expect(last_response.status).to eq(200)
      end

      post "/newsletters/fetch", {}, { "REMOTE_ADDR" => "203.0.113.6" }
      expect(last_response.status).to eq(429)
    end

    it "does not throttle /newsletters GET requests" do
      get "/newsletters", {}, { "REMOTE_ADDR" => "203.0.113.6" }
      expect(last_response.status).to eq(200)
    end

    it "throttles POST /demo/notices after 30 hits and POST /notices after 60 hits" do
      30.times do
        post "/demo/notices/demo-1/skip", {}, { "REMOTE_ADDR" => "203.0.113.7" }
        expect(last_response.status).to eq(200)
      end
      post "/demo/notices/demo-1/skip", {}, { "REMOTE_ADDR" => "203.0.113.7" }
      expect(last_response.status).to eq(429)

      60.times do
        post "/notices/abc/skip", {}, { "REMOTE_ADDR" => "203.0.113.8" }
        expect(last_response.status).to eq(200)
      end
      post "/notices/abc/skip", {}, { "REMOTE_ADDR" => "203.0.113.8" }
      expect(last_response.status).to eq(429)
    end

    it "normalizes duplicate slashes in paths before matching throttles" do
      20.times do
        get "/auth/login", {}, { "PATH_INFO" => "//auth/login", "REMOTE_ADDR" => "203.0.113.9" }
        expect(last_response.status).to eq(200)
      end

      get "/auth/login", {}, { "PATH_INFO" => "//auth/login", "REMOTE_ADDR" => "203.0.113.9" }
      expect(last_response.status).to eq(429)
    end

    it "applies a global 120/60s throttle on non-static paths and skips allowlisted static assets" do
      120.times do
        get "/demo", {}, { "REMOTE_ADDR" => "203.0.113.10" }
        expect(last_response.status).to eq(200)
      end
      get "/demo", {}, { "REMOTE_ADDR" => "203.0.113.10" }
      expect(last_response.status).to eq(429)
      expect(last_response.headers["retry-after"]).to eq("60")

      get "/css/base.css", {}, { "REMOTE_ADDR" => "203.0.113.10" }
      expect(last_response.status).to eq(200)
    end

    it "throttles POST /settings after 20 hits" do
      20.times do
        post "/settings", {}, { "REMOTE_ADDR" => "203.0.113.11" }
        expect(last_response.status).to eq(200)
      end
      post "/settings", {}, { "REMOTE_ADDR" => "203.0.113.11" }
      expect(last_response.status).to eq(429)
    end

    it "bans scanner IPs after 3 recon probes and logs redacted events" do
      logger = instance_double(Logger, warn: nil)
      described_class.configure!(logger: logger)

      3.times do
        get "/.env", {}, { "REMOTE_ADDR" => "203.0.113.20" }
        expect(last_response.status).to eq(403)
      end

      get "/", {}, { "REMOTE_ADDR" => "203.0.113.20" }
      expect(last_response.status).to eq(403)
      expect(logger).to have_received(:warn).with(hash_including(event: "scanner_banned")).at_least(:once)
    end
  end
end
