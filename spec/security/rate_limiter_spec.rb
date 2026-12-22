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

    it "resolves the correct hop from a crafted 2000-entry XFF without parsing every entry" do
      long_xff = (["203.0.113.99"] + (["198.51.100.1"] * 2000) + ["10.0.0.5"]).join(", ")
      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => long_xff },
        ip: "10.0.0.5"
      )
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"])
      ).to eq("198.51.100.1")
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("10.0.0.5")
    end

    it "still resolves the stepped IP when the shadow logger raises" do
      logger = instance_double(Logger, info: nil)
      allow(logger).to receive(:info).and_raise(StandardError, "log boom")
      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "198.51.100.77, 10.0.0.5" },
        ip: "10.0.0.5"
      )
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"], logger: logger)
      ).to eq("198.51.100.77")
    end

    it "does not step left from public DNS resolver ranges removed from the trusted proxy snapshot" do
      snapshot = File.read(File.expand_path("../../config/trusted_proxy_cidrs.txt", __dir__))
                     .lines.map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
      expect(snapshot).not_to include("8.8.8.0/24", "8.8.4.0/24")

      req = instance_double(
        Rack::Request,
        env: { "HTTP_X_FORWARDED_FOR" => "203.0.113.99, 8.8.8.8" },
        ip: "8.8.8.8"
      )
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: snapshot)
      ).to eq("8.8.8.8")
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
      expect(last_response.headers["retry-after"].to_i).to be_between(1, 60)

      get "/css/base.css", {}, { "REMOTE_ADDR" => "203.0.113.10" }
      expect(last_response.status).to eq(200)
    end

    it "safelists /healthz so probes are never throttled, banned, or store-dependent" do
      121.times do
        get "/healthz", {}, { "REMOTE_ADDR" => "203.0.113.40" }
        expect(last_response.status).to eq(200)
      end
    end

    it "registers exactly one healthz safelist and stays idempotent across re-configure" do
      described_class.configure!
      expect(Rack::Attack.safelists.keys).to eq(["healthz"])
    end

    it "clears anonymous blocklists and tracks on re-configure" do
      Rack::Attack.blocklist { |_req| true }
      Rack::Attack.track("stale/track") { |_req| true }
      expect(Rack::Attack.configuration.anonymous_blocklists).not_to be_empty
      expect(Rack::Attack.tracks.keys).to include("stale/track")

      described_class.configure!

      expect(Rack::Attack.configuration.anonymous_blocklists).to be_empty
      expect(Rack::Attack.tracks).to be_empty
    end

    it "serves /healthz with a raising store while other paths fail visibly" do
      raising_store = instance_double(SchoolBell::Store::RateLimitStore)
      allow(raising_store).to receive(:read).and_raise(StandardError, "firestore unavailable")
      allow(raising_store).to receive(:increment).and_raise(StandardError, "firestore unavailable")
      allow(raising_store).to receive(:write).and_raise(StandardError, "firestore unavailable")
      allow(raising_store).to receive(:delete)
      allow(raising_store).to receive(:clear)
      described_class.configure!(store: raising_store)

      get "/healthz", {}, { "REMOTE_ADDR" => "203.0.113.41" }
      expect(last_response.status).to eq(200)
      expect { get "/demo", {}, { "REMOTE_ADDR" => "203.0.113.41" } }.to raise_error(StandardError)
      described_class.configure!
    end

    it "throttles POST /routines after 60 hits" do
      60.times do
        post "/routines/abc123/sync", {}, { "REMOTE_ADDR" => "203.0.113.42" }
        expect(last_response.status).to eq(200)
      end
      post "/routines/abc123/sync", {}, { "REMOTE_ADDR" => "203.0.113.42" }
      expect(last_response.status).to eq(429)
    end

    it "computes Retry-After from seconds remaining in the window" do
      req = instance_double(
        Rack::Request,
        env: { "rack.attack.match_data" => { period: 60, epoch_time: 125 }, "rack.attack.matched" => "global/ip" },
        request_method: "GET", path: "/demo"
      )
      _status, headers, = Rack::Attack.throttled_responder.call(req)
      expect(headers["retry-after"]).to eq("55")

      zero_period_req = instance_double(
        Rack::Request,
        env: { "rack.attack.match_data" => { period: 0, epoch_time: 125 }, "rack.attack.matched" => "global/ip" },
        request_method: "GET", path: "/demo"
      )
      _status, headers, = Rack::Attack.throttled_responder.call(zero_period_req)
      expect(headers["retry-after"]).to eq("60")
    end

    it "preserves responder statuses when the responder logger raises" do
      logger = instance_double(Logger, warn: nil)
      allow(logger).to receive(:warn).and_raise(StandardError, "log boom")
      described_class.configure!(logger: logger)

      req = instance_double(
        Rack::Request,
        env: { "rack.attack.match_data" => { period: 60 }, "rack.attack.matched" => "global/ip" },
        request_method: "GET", path: "/demo"
      )
      status, = Rack::Attack.throttled_responder.call(req)
      expect(status).to eq(429)
      status, = Rack::Attack.blocklisted_responder.call(req)
      expect(status).to eq(403)
    end

    it "bans a scanner whose probes straddle an epoch-bucket boundary" do
      t0 = Time.utc(2026, 1, 1, 12, 0, 58)
      allow(Time).to receive(:now).and_return(t0)
      2.times do
        get "/.env", {}, { "REMOTE_ADDR" => "203.0.113.43" }
        expect(last_response.status).to eq(403)
      end

      allow(Time).to receive(:now).and_return(t0 + 3)
      get "/.env", {}, { "REMOTE_ADDR" => "203.0.113.43" }
      expect(last_response.status).to eq(403)

      get "/", {}, { "REMOTE_ADDR" => "203.0.113.43" }
      expect(last_response.status).to eq(403)
    end

    it "shadow-logs left-stepping client_ip decisions only when opted in" do
      logger = instance_double(Logger, warn: nil, info: nil)
      described_class.configure!(
        trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"], logger: logger, log_left_steps: true
      )
      get "/demo", {}, { "REMOTE_ADDR" => "10.0.0.5", "HTTP_X_FORWARDED_FOR" => "198.51.100.77, 10.0.0.5" }
      expect(logger).to have_received(:info).with(hash_including(event: "client_ip_left_step")).at_least(:once)

      quiet_logger = instance_double(Logger, warn: nil, info: nil)
      described_class.configure!(
        trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"], logger: quiet_logger
      )
      get "/demo", {}, { "REMOTE_ADDR" => "10.0.0.6", "HTTP_X_FORWARDED_FOR" => "198.51.100.78, 10.0.0.6" }
      expect(quiet_logger).not_to have_received(:info).with(hash_including(event: "client_ip_left_step"))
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

    it "detects segment-aware scanner probe variants without flagging legit paths" do
      ["/app/.env", "/shell.php/", "/.aws/credentials", "/config.json"].each do |path|
        req = instance_double(Rack::Request, path: path, env: { "QUERY_STRING" => "" })
        expect(described_class.scanner_probe?(req)).to be(true), "expected #{path} to be a probe"
      end

      ["/css/base.css", "/htmx.min.js", "/notices/#{"a" * 64}/skip", "/demo", "/routines"].each do |path|
        req = instance_double(Rack::Request, path: path, env: { "QUERY_STRING" => "" })
        expect(described_class.scanner_probe?(req)).to be(false), "expected #{path} not to be a probe"
      end
    end

    it "bans scanners after 3 mid-path probe variants" do
      3.times do
        get "/app/.env", {}, { "REMOTE_ADDR" => "203.0.113.44" }
        expect(last_response.status).to eq(403)
      end

      get "/", {}, { "REMOTE_ADDR" => "203.0.113.44" }
      expect(last_response.status).to eq(403)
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

  describe SchoolBell::Security::RateLimitGuard do
    it "returns a controlled 503 when the downstream (store-backed) app raises" do
      guard = described_class.new(->(_env) { raise StandardError, "firestore unavailable" })
      status, headers, body = guard.call({})

      expect(status).to eq(503)
      expect(headers["content-type"]).to eq("text/plain")
      expect(body.join).to eq("Service Unavailable")
    end

    it "still returns 503 when the logger raises" do
      logger = instance_double(Logger, error: nil)
      allow(logger).to receive(:error).and_raise(StandardError, "log boom")
      guard = described_class.new(->(_env) { raise StandardError, "boom" }, logger: logger)

      status, = guard.call({})
      expect(status).to eq(503)
    end

    it "passes successful responses through and propagates Interrupt" do
      ok_guard = described_class.new(->(_env) { [200, { "content-type" => "text/plain" }, ["ok"]] })
      status, = ok_guard.call({})
      expect(status).to eq(200)

      interrupting = described_class.new(->(_env) { raise Interrupt })
      expect { interrupting.call({}) }.to raise_error(Interrupt)
    end
  end
end
