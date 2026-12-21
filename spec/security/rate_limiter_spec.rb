# frozen_string_literal: true

require "spec_helper"
require "logger"
require_relative "../../lib/security/rate_limiter"
require_relative "../../lib/store/rate_limit_store"
require_relative "../support/fake_firestore"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::RateLimiter do
  include RackMiddlewareHelpers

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

    it "ignores untrusted leftward hops and uses the rightmost appended IP" do
      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.9, 10.0.0.1" },
        ip: "127.0.0.1"
      )
      expect(described_class.client_ip(req, trusted_hops: 1)).to eq("10.0.0.1")
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("10.0.0.1")
      expect(described_class.client_ip(req, trusted_hops: 5)).to eq("10.0.0.1")
    end

    it "returns the trustworthy rightmost IP for direct run.app requests with spoofed XFF" do
      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "198.51.100.77, 203.0.113.10" },
        ip: "203.0.113.10"
      )
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("203.0.113.10")
    end

    it "steps back one hop only when the rightmost entry is in configured trusted proxy CIDRs" do
      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "198.51.100.77, 203.0.113.10, 10.0.0.5" },
        ip: "10.0.0.5"
      )
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"])
      ).to eq("203.0.113.10")
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["192.0.2.0/24"])
      ).to eq("10.0.0.5")
    end

    it "normalizes IPv4-mapped IPv6 entries and ignores blank/invalid trusted proxy CIDRs" do
      mapped = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "::ffff:203.0.113.10" },
        ip: "127.0.0.1"
      )
      expect(described_class.client_ip(mapped)).to eq("203.0.113.10")

      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 10.0.0.5" },
        ip: "10.0.0.5"
      )
      expect(
        described_class.client_ip(req, trusted_hops: 2,
                                       trusted_proxy_cidrs: ["", "not-a-cidr", "10.0.0.0/8"])
      ).to eq("198.51.100.1")
    end

    it "validates IP entries and falls back to req.ip when no valid XFF entries exist" do
      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "not-an-ip, 203.0.113.10" },
        ip: "203.0.113.10"
      )
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("203.0.113.10")

      bad = instance_double(Rack::Request, env: { "HTTP_X_FORWARDED_FOR" => "garbage" }, ip: "192.0.2.5")
      expect(described_class.client_ip(bad)).to eq("192.0.2.5")
    end
  end

  describe ".configure!" do
    include Rack::Test::Methods

    let(:inner_app) { pass_through_app }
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

    it "parses trusted proxy CIDRs once per configure! call" do
      expect(described_class).to receive(:trusted_proxy_networks).once.and_call_original

      described_class.configure!(trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"])
    end

    it "throttles /auth requests after 20 hits" do
      20.times do
        get "/auth/login", {}, { "REMOTE_ADDR" => "203.0.113.5" }
        expect(last_response.status).to eq(200)
      end

      get "/auth/login", {}, { "REMOTE_ADDR" => "203.0.113.5" }
      expect(last_response.status).to eq(429)
    end

    it "shares throttle counters across store instances over one backing client (two app instances)" do
      backing = {}
      client = FakeFirestore::Client.new(backing)
      first_instance_store = SchoolBell::Store::RateLimitStore.new(client: client, prefix: "prod_")
      second_instance_store = SchoolBell::Store::RateLimitStore.new(client: client, prefix: "prod_")

      described_class.configure!(store: first_instance_store)
      15.times do
        get "/auth/login", {}, { "REMOTE_ADDR" => "203.0.113.30" }
        expect(last_response.status).to eq(200)
      end

      described_class.configure!(store: second_instance_store)
      5.times do
        get "/auth/login", {}, { "REMOTE_ADDR" => "203.0.113.30" }
        expect(last_response.status).to eq(200)
      end

      get "/auth/login", {}, { "REMOTE_ADDR" => "203.0.113.30" }
      expect(last_response.status).to eq(429)
    end

    it "shares scanner bans across store instances over one backing client" do
      backing = {}
      client = FakeFirestore::Client.new(backing)
      described_class.configure!(
        store: SchoolBell::Store::RateLimitStore.new(client: client, prefix: "prod_")
      )

      3.times { get "/.env", {}, { "REMOTE_ADDR" => "203.0.113.31" } }

      described_class.configure!(
        store: SchoolBell::Store::RateLimitStore.new(client: client, prefix: "prod_")
      )
      get "/", {}, { "REMOTE_ADDR" => "203.0.113.31" }
      expect(last_response.status).to eq(403)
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

    it "allows disabling scanner ban, logs throttled responders, and tolerates nil logger" do
      logger = instance_double(Logger, warn: nil)
      described_class.configure!(logger: logger, scanner_ban_enabled: false)
      expect(Rack::Attack.blocklists).to be_empty

      req = instance_double(
        Rack::Request,
        env: { "rack.attack.match_data" => { period: 60 }, "rack.attack.matched" => "global/ip" },
        request_method: "GET", path: "/demo"
      )
      expect(logger).to receive(:warn).with(hash_including(event: "rate_limit_triggered"))
      status, = Rack::Attack.throttled_responder.call(req)
      expect(status).to eq(429)

      described_class.configure!(logger: nil, scanner_ban_enabled: false)
      status, = Rack::Attack.blocklisted_responder.call(req)
      expect(status).to eq(403)
    end

    it "detects scanner path traversal probes" do
      req = instance_double(Rack::Request, path: "/a/../b", env: { "QUERY_STRING" => "" })
      expect(described_class.scanner_probe?(req)).to be(true)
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
