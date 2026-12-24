# frozen_string_literal: true

require "spec_helper"
require "logger"
require_relative "../../lib/security/rate_limiter"
require_relative "../../lib/store/rate_limit_store"
require_relative "../support/fake_firestore"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::RateLimiter do
  include RackMiddlewareHelpers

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
      # A new minute starts a new count, so the real clock could fail these.
      allow(Time).to receive(:now).and_return(Time.utc(2026, 1, 1, 12, 0, 5))
    end

    def hit_endpoint(verb, path, limit:, env:)
      limit.times do
        public_send(verb, path, {}, env)
        expect(last_response.status).to eq(200)
      end

      public_send(verb, path, {}, env)
      expect(last_response.status).to eq(429)
      yield(last_response) if block_given?
    end

    def shared_rate_limit_store(backing)
      SchoolBell::Store::RateLimitStore.new(client: FakeFirestore::Client.new(backing), prefix: "prod_")
    end

    def attack_req(period:, epoch_time: nil)
      match_data = { period: period }
      match_data[:epoch_time] = epoch_time unless epoch_time.nil?
      instance_double(
        Rack::Request,
        env: { "rack.attack.match_data" => match_data, "rack.attack.matched" => "global/ip" },
        request_method: "GET", path: "/demo"
      )
    end

    it "parses trusted proxy CIDRs once per configure! call" do
      expect(SchoolBell::Security::ClientIp).to receive(:trusted_proxy_networks).once.and_call_original

      described_class.configure!(trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"])
    end

    it "throttles /auth requests after 20 hits" do
      hit_endpoint(:get, "/auth/login", limit: 20, env: { "REMOTE_ADDR" => "203.0.113.5" })
    end

    it "shares throttle counters across store instances over one backing client (two app instances)" do
      backing = {}
      first_instance_store = shared_rate_limit_store(backing)
      second_instance_store = shared_rate_limit_store(backing)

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
      described_class.configure!(store: shared_rate_limit_store(backing))

      3.times { get "/.env", {}, { "REMOTE_ADDR" => "203.0.113.31" } }

      described_class.configure!(store: shared_rate_limit_store(backing))
      get "/", {}, { "REMOTE_ADDR" => "203.0.113.31" }
      expect(last_response.status).to eq(403)
    end

    it "throttles /newsletters POST requests after 30 hits" do
      hit_endpoint(:post, "/newsletters/fetch", limit: 30, env: { "REMOTE_ADDR" => "203.0.113.6" })
    end

    it "does not throttle /newsletters GET requests" do
      statuses = Array.new(31) do
        get "/newsletters", {}, { "REMOTE_ADDR" => "203.0.113.6" }
        last_response.status
      end

      expect(statuses).to all(eq(200))
    end

    it "bans a scanner for 900 seconds" do
      start = Time.utc(2026, 1, 1, 12, 0, 5)
      3.times { get "/.env", {}, { "REMOTE_ADDR" => "203.0.113.45" } }

      statuses = [899, 901].map do |seconds_later|
        allow(Time).to receive(:now).and_return(start + seconds_later)
        get "/", {}, { "REMOTE_ADDR" => "203.0.113.45" }
        last_response.status
      end

      expect(statuses).to eq([403, 200])
    end

    it "throttles POST /demo/notices after 30 hits and POST /notices after 60 hits" do
      hit_endpoint(:post, "/demo/notices/demo-1/skip", limit: 30, env: { "REMOTE_ADDR" => "203.0.113.7" })
      hit_endpoint(:post, "/notices/abc/skip", limit: 60, env: { "REMOTE_ADDR" => "203.0.113.8" })
    end

    it "normalizes duplicate slashes in paths before matching throttles" do
      hit_endpoint(:get, "/auth/login", limit: 20,
                                        env: { "PATH_INFO" => "//auth/login", "REMOTE_ADDR" => "203.0.113.9" })
    end

    it "applies a global 120/60s throttle on non-static paths and skips allowlisted static assets" do
      hit_endpoint(:get, "/demo", limit: 120, env: { "REMOTE_ADDR" => "203.0.113.10" }) do |response|
        expect(response.headers["retry-after"].to_i).to be_between(1, 60)
      end

      get "/css/base.css", {}, { "REMOTE_ADDR" => "203.0.113.10" }
      expect(last_response.status).to eq(200)
    end

    it "safelists /healthz so probes are never throttled, banned, or store-dependent" do
      121.times do
        get "/healthz", {}, { "REMOTE_ADDR" => "203.0.113.40" }
        expect(last_response.status).to eq(200)
      end
    end

    it "throttles static assets after 300 hits per IP" do
      hit_endpoint(:get, "/css/base.css", limit: 300, env: { "REMOTE_ADDR" => "203.0.113.50" }) do |response|
        expect(response.headers["retry-after"]).to eq("55")
      end

      get "/css/base.css", {}, { "REMOTE_ADDR" => "203.0.113.53" }
      expect(last_response.status).to eq(200)
    end

    it "never touches the shared store for static assets" do
      store = instance_spy(SchoolBell::Store::RateLimitStore)
      described_class.configure!(store: store)

      get "/css/base.css", {}, { "REMOTE_ADDR" => "203.0.113.51" }

      expect(last_response.status).to eq(200)
      %i[read write increment].each { |operation| expect(store).not_to have_received(operation) }
    ensure
      described_class.configure!
    end

    it "still serves static assets to a banned scanner" do
      3.times { get "/.env", {}, { "REMOTE_ADDR" => "203.0.113.52" } }

      get "/demo", {}, { "REMOTE_ADDR" => "203.0.113.52" }
      expect(last_response.status).to eq(403)
      get "/css/base.css", {}, { "REMOTE_ADDR" => "203.0.113.52" }
      expect(last_response.status).to eq(200)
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

    it "treats an identical re-configure as a no-op but reconfigures for a different logger" do
      store = SchoolBell::Security::MemoryStore.new
      logger = instance_double(Logger, warn: nil)
      described_class.configure!(store: store, logger: logger, trusted_proxy_cidrs: ["10.0.0.0/8"])

      Rack::Attack.track("stale/track") { |_req| true }
      described_class.configure!(store: store, logger: logger, trusted_proxy_cidrs: ["10.0.0.0/8"].dup)
      expect(Rack::Attack.tracks.keys).to include("stale/track")

      other_logger = instance_double(Logger, warn: nil)
      described_class.configure!(store: store, logger: other_logger, trusted_proxy_cidrs: ["10.0.0.0/8"])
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
      hit_endpoint(:post, "/routines/abc123/sync", limit: 60, env: { "REMOTE_ADDR" => "203.0.113.42" })
    end

    it "computes Retry-After from seconds remaining in the window" do
      req = attack_req(period: 60, epoch_time: 125)
      _status, headers, = Rack::Attack.throttled_responder.call(req)
      expect(headers["retry-after"]).to eq("55")

      zero_period_req = attack_req(period: 0, epoch_time: 125)
      _status, headers, = Rack::Attack.throttled_responder.call(zero_period_req)
      expect(headers["retry-after"]).to eq("60")
    end

    it "preserves responder statuses when the responder logger raises" do
      logger = raising_logger(:warn)
      described_class.configure!(logger: logger)

      req = attack_req(period: 60)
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
      hit_endpoint(:post, "/settings", limit: 20, env: { "REMOTE_ADDR" => "203.0.113.11" })
    end

    it "allows disabling scanner ban, logs throttled responders, and tolerates nil logger" do
      logger = instance_double(Logger, warn: nil)
      described_class.configure!(logger: logger, scanner_ban_enabled: false)
      expect(Rack::Attack.blocklists).to be_empty

      req = attack_req(period: 60)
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
      ["/app/.env", "/shell.php/", "/.aws/credentials", "/config.json", "/a%00b"].each do |path|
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
      logger = raising_logger(:error)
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
