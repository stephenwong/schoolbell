# frozen_string_literal: true

require "spec_helper"
require "logger"
require_relative "../../lib/security/request_guard"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::RequestGuard do
  include Rack::Test::Methods
  include RackMiddlewareHelpers

  let(:logger) { instance_double(Logger, warn: nil) }
  let(:allowed_hosts) { [] }
  let(:trusted_proxy_cidrs) { [] }
  let(:inner_app) { pass_through_app }
  let(:app) do
    described_class.new(inner_app, allowed_hosts: allowed_hosts,
                                   trusted_proxy_cidrs: trusted_proxy_cidrs, logger: logger)
  end

  def expect_request_rejected(reason, times: nil)
    if times
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "request_rejected", reason: reason))
        .exactly(times).times
    else
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "request_rejected", reason: reason))
    end
  end

  describe "HTTP method allowlist" do
    it "allows GET, HEAD, and POST" do
      %i[get head post].each do |method|
        public_send(method, "/")
        expect(last_response.status).to eq(200)
      end
    end

    it "rejects disallowed methods with 405 and Allow header" do
      %i[put patch delete options].each do |method|
        public_send(method, "/")
        expect(last_response.status).to eq(405)
        expect(last_response.headers["allow"]).to eq("GET, HEAD, POST")
      end

      expect_request_rejected("method_not_allowed", times: 4)
    end
  end

  describe "URI length limits" do
    it "allows a query of 4096 bytes and a path of 1024, and nothing longer" do
      lengths = { "query of 4096" => ["/", "x" * 4096], "query of 4097" => ["/", "x" * 4097],
                  "path of 1024" => ["/#{"x" * 1023}", ""], "path of 1025" => ["/#{"x" * 1024}", ""] }
      statuses = lengths.transform_values do |(path, query)|
        app.call(rack_env("PATH_INFO" => path, "QUERY_STRING" => query)).first
      end

      expect(statuses).to eq("query of 4096" => 200, "query of 4097" => 414,
                             "path of 1024" => 200, "path of 1025" => 414)
      expect_request_rejected("uri_too_long", times: 2)
    end
  end

  describe "null byte rejection" do
    it "rejects a null byte in the path or query, literal or encoded, with 400" do
      requests = { "literal in path" => { "PATH_INFO" => "/foo\0bar" },
                   "encoded in path" => { "PATH_INFO" => "/foo%00bar" },
                   "encoded at the end" => { "PATH_INFO" => "/foo%00" },
                   "encoded in query" => { "QUERY_STRING" => "x=1%002" } }
      statuses = requests.transform_values { |env| app.call(rack_env(env)).first }

      expect(statuses).to eq(requests.transform_values { 400 })
      expect_request_rejected("null_byte", times: 4)
    end
  end

  describe "Fetch Metadata defense-in-depth" do
    it "rejects cross-site POST requests with 403" do
      post "/notices/1/skip", {}, { "HTTP_SEC_FETCH_SITE" => "cross-site" }

      expect(last_response.status).to eq(403)
      expect_request_rejected("cross_site_post")
    end

    it "allows same-origin POST and cross-site GET requests" do
      post "/notices/1/skip", {}, { "HTTP_SEC_FETCH_SITE" => "same-origin" }
      expect(last_response.status).to eq(200)

      get "/", {}, { "HTTP_SEC_FETCH_SITE" => "cross-site" }
      expect(last_response.status).to eq(200)
    end
  end

  describe "Host allowlist" do
    let(:allowed_host) { "schoolbell.example.com" }
    let(:allowed_hosts) { [allowed_host] }
    let(:run_app_host) { "schoolbell-prod-abc123-ts.a.run.app" }
    let(:trusted_xff) { "198.51.100.1, 203.0.113.99" }
    let(:trusted_proxy_cidrs) { ["203.0.113.0/24"] }

    def forwarded_host_env(overrides = {})
      env = {
        "HTTP_HOST" => run_app_host,
        "HTTP_X_FORWARDED_HOST" => allowed_host,
        "HTTP_X_FORWARDED_FOR" => trusted_xff
      }.merge(overrides)
      env.compact
    end

    def status_of(headers)
      get "/", {}, headers
      last_response.status
    end

    it "allows these Hosts" do
      chain = { "HTTP_X_FORWARDED_FOR" => trusted_xff }
      allowed = {
        "another case, with a port" => { "HTTP_HOST" => "SchoolBell.Example.Com:443" }.merge(chain),
        "trailing dot" => { "HTTP_HOST" => "#{allowed_host}." }.merge(chain),
        "trailing dot with a port" => { "HTTP_HOST" => "#{allowed_host}.:443" }.merge(chain),
        "internal, forwarded host with a dot" => forwarded_host_env("HTTP_HOST" => "internal:8080",
                                                                    "HTTP_X_FORWARDED_HOST" => "#{allowed_host}."),
        "internal, last forwarded host" =>
          forwarded_host_env("HTTP_HOST" => "internal:8080", "HTTP_X_FORWARDED_HOST" => "proxy.local, #{allowed_host}"),
        "Cloud Run Host" => forwarded_host_env,
        "chain proved by the peer alone" => forwarded_host_env("HTTP_X_FORWARDED_FOR" => nil,
                                                               "REMOTE_ADDR" => "203.0.113.99"),
        "IPv4-mapped last entry" => forwarded_host_env("HTTP_X_FORWARDED_FOR" => "198.51.100.1, ::ffff:203.0.113.99"),
        "junk after a trusted entry" => forwarded_host_env("HTTP_X_FORWARDED_FOR" => "203.0.113.99, garbage"),
        "only junk, trusted peer" => forwarded_host_env("HTTP_X_FORWARDED_FOR" => "garbage",
                                                        "REMOTE_ADDR" => "203.0.113.99"),
        "localhost" => forwarded_host_env("HTTP_HOST" => "localhost:8080", "HTTP_X_FORWARDED_FOR" => "203.0.113.99")
      }

      expect(allowed.transform_values { |headers| status_of(headers) }).to eq(allowed.transform_values { 200 })
    end

    it "refuses these Hosts with 403, and logs why" do
      refused = {
        "direct, untrusted chain" => { "HTTP_HOST" => allowed_host,
                                       "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 192.0.2.9" },
        "two trailing dots" => { "HTTP_HOST" => "#{allowed_host}..", "HTTP_X_FORWARDED_FOR" => trusted_xff },
        "internal, no chain" => forwarded_host_env("HTTP_HOST" => "localhost:8080", "HTTP_X_FORWARDED_FOR" => nil),
        "stranger, allowed forwarded host" => forwarded_host_env("HTTP_HOST" => "evil.example.com"),
        "bare word, allowed forwarded host" => forwarded_host_env("HTTP_HOST" => "evil"),
        "Cloud Run Host, no chain" => forwarded_host_env("HTTP_X_FORWARDED_FOR" => nil),
        "only an earlier entry trusted" => forwarded_host_env("HTTP_X_FORWARDED_FOR" => "203.0.113.99, 198.51.100.10"),
        "last forwarded host a stranger" =>
          forwarded_host_env("HTTP_X_FORWARDED_HOST" => "#{allowed_host}, evil.example.com"),
        "stranger" => { "HTTP_HOST" => "evil.example.com" },
        "malformed" => { "HTTP_HOST" => "bad host" }
      }

      results = refused.transform_values do |headers|
        RSpec::Mocks.space.proxy_for(logger).reset
        allow(logger).to receive(:warn)
        status = status_of(headers)
        expect(logger).to have_received(:warn).with(hash_including(reason: "invalid_host")).once
        status
      end

      expect(results).to eq(refused.transform_values { 403 })
    end

    it "allows a direct allowlisted Host without a chain when no proxy networks are configured" do
      dev_app = described_class.new(inner_app, allowed_hosts: [allowed_host], logger: logger)
      status, = dev_app.call(rack_env("HTTP_HOST" => allowed_host))
      expect(status).to eq(200)
    end

    it "rejects a missing peer even when the trusted network is 0.0.0.0/0" do
      zero_net_app = described_class.new(inner_app, allowed_hosts: [allowed_host],
                                                    trusted_proxy_cidrs: ["0.0.0.0/0"], logger: logger)
      status, = zero_net_app.call(rack_env("HTTP_HOST" => "internal:8080",
                                           "HTTP_X_FORWARDED_HOST" => allowed_host))

      expect(status).to eq(403)
    end

    context "with an IPv6 trusted proxy network" do
      let(:trusted_proxy_cidrs) { ["2001:db8::/32"] }

      it "accepts a rightmost IPv6 entry inside the trusted network" do
        get "/", {}, forwarded_host_env("HTTP_X_FORWARDED_FOR" => "2001:db8::1")
        expect(last_response.status).to eq(200)
      end
    end

    it "tolerates malformed programmatic allowlist entries without crashing" do
      silent = described_class.new(inner_app, allowed_hosts: ["bad host", allowed_host])
      status, = silent.call("REQUEST_METHOD" => "GET", "PATH_INFO" => "/", "QUERY_STRING" => "",
                            "HTTP_HOST" => allowed_host)
      expect(status).to eq(200)
    end

    it "tolerates nil logger on rejection" do
      silent_app = described_class.new(inner_app, allowed_hosts: [allowed_host])
      status, = silent_app.call(rack_env("REQUEST_METHOD" => "DELETE"))
      expect(status).to eq(405)
    end

    it "deep-freezes shared rejection constants and returns dups" do
      expect(described_class::METHOD_NOT_ALLOWED).to be_frozen
      expect(described_class::METHOD_NOT_ALLOWED[1]).to be_frozen
      expect(described_class::METHOD_NOT_ALLOWED[2]).to be_frozen
      expect(described_class::FORBIDDEN[1]).to be_frozen

      _status, headers, _body = app.call(rack_env("REQUEST_METHOD" => "DELETE"))
      headers["x-pollution"] = "1"
      expect(described_class::METHOD_NOT_ALLOWED[1].keys).to eq(%w[content-type allow])
    end

    it "preserves the rejection status when the logger raises" do
      logger_double = raising_logger(:warn)
      raising_app = described_class.new(inner_app, logger: logger_double)

      status, = raising_app.call(rack_env("REQUEST_METHOD" => "DELETE"))
      expect(status).to eq(405)
    end

    it "rejects invalid-UTF8 env values fail-closed without raising" do
      invalid = ->(str) { str.dup.force_encoding(Encoding::UTF_8) }

      status, = app.call(rack_env("PATH_INFO" => invalid.call("/foo\0bad\xFF")))
      expect(status).to eq(400)

      status, = app.call(rack_env("HTTP_HOST" => invalid.call("bad\xFF.example.com")))
      expect(status).to eq(403)

      status, = app.call(rack_env(
                           "HTTP_HOST" => "internal:8080",
                           "HTTP_X_FORWARDED_HOST" => invalid.call("bad\xFF.example.com"),
                           "HTTP_X_FORWARDED_FOR" => invalid.call("203.0.113.99,\xFF")
                         ))
      expect(status).to eq(403)
    end

    it "exempts /healthz from host validation" do
      get "/healthz", {}, { "HTTP_HOST" => "10.0.0.1:8080" }
      expect(last_response.status).to eq(200)
    end
  end
end
