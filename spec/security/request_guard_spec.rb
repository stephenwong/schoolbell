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

      expect(logger).to have_received(:warn)
        .with(hash_including(event: "request_rejected", reason: "method_not_allowed"))
        .exactly(4).times
    end
  end

  describe "URI length limits" do
    it "rejects QUERY_STRING exceeding 4096 bytes with 414" do
      get "/", nil, { "QUERY_STRING" => "a=#{"x" * 4096}" }

      expect(last_response.status).to eq(414)
      expect(logger).to have_received(:warn).with(hash_including(event: "request_rejected", reason: "uri_too_long"))
    end

    it "allows QUERY_STRING up to 4096 bytes" do
      get "/", nil, { "QUERY_STRING" => "a=#{"x" * 4094}" }
      expect(last_response.status).to eq(200)
    end

    it "rejects PATH_INFO exceeding 1024 bytes with 414" do
      get "/#{"x" * 1024}"

      expect(last_response.status).to eq(414)
      expect(logger).to have_received(:warn).with(hash_including(event: "request_rejected", reason: "uri_too_long"))
    end
  end

  describe "null byte rejection" do
    it "rejects literal null byte in PATH_INFO with 400" do
      status, = app.call(rack_env("PATH_INFO" => "/foo\0bar"))

      expect(status).to eq(400)
      expect(logger).to have_received(:warn).with(hash_including(event: "request_rejected", reason: "null_byte"))
    end

    it "rejects encoded %00 in PATH_INFO or QUERY_STRING with 400" do
      ["/foo%00bar", "/foo%00"].each do |path|
        status, = app.call(rack_env("PATH_INFO" => path))
        expect(status).to eq(400)
      end

      status, = app.call(rack_env("QUERY_STRING" => "x=1%002"))
      expect(status).to eq(400)
    end
  end

  describe "Fetch Metadata defense-in-depth" do
    it "rejects cross-site POST requests with 403" do
      post "/notices/1/skip", {}, { "HTTP_SEC_FETCH_SITE" => "cross-site" }

      expect(last_response.status).to eq(403)
      expect(logger).to have_received(:warn).with(hash_including(event: "request_rejected", reason: "cross_site_post"))
    end

    it "allows same-origin POST and cross-site GET requests" do
      post "/notices/1/skip", {}, { "HTTP_SEC_FETCH_SITE" => "same-origin" }
      expect(last_response.status).to eq(200)

      get "/", {}, { "HTTP_SEC_FETCH_SITE" => "cross-site" }
      expect(last_response.status).to eq(200)
    end
  end

  describe "Host allowlist" do
    let(:allowed_hosts) { ["schoolbell.example.com"] }
    let(:trusted_proxy_cidrs) { ["203.0.113.0/24"] }

    it "allows matching Host (stripping port, downcasing) with a trusted chain" do
      get "/", {}, { "HTTP_HOST" => "SchoolBell.Example.Com:443",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "rejects a direct allowlisted Host without a trusted chain when proxy networks are configured" do
      get "/", {}, { "HTTP_HOST" => "schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 192.0.2.9" }
      expect(last_response.status).to eq(403)
    end

    it "allows a direct allowlisted Host without a chain when no proxy networks are configured" do
      dev_app = described_class.new(inner_app, allowed_hosts: ["schoolbell.example.com"], logger: logger)
      status, = dev_app.call(rack_env("HTTP_HOST" => "schoolbell.example.com"))
      expect(status).to eq(200)
    end

    it "allows trailing-dot Hosts (with and without port) with a trusted chain" do
      get "/", {}, { "HTTP_HOST" => "schoolbell.example.com.",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(200)

      get "/", {}, { "HTTP_HOST" => "schoolbell.example.com.:443",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "rejects double-trailing-dot Hosts" do
      get "/", {}, { "HTTP_HOST" => "schoolbell.example.com..",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(403)
    end

    it "allows a trailing-dot forwarded Host for internal proxy hosts with a trusted chain" do
      get "/", {}, { "HTTP_HOST" => "internal:8080", "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com.",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "allows matching X-Forwarded-Host for internal proxy hosts with a trusted chain" do
      get "/", {}, { "HTTP_HOST" => "internal:8080", "HTTP_X_FORWARDED_HOST" => "proxy.local, schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "rejects X-Forwarded-Host fallback for internal hosts without a trusted chain" do
      get "/", {}, { "HTTP_HOST" => "localhost:8080", "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com" }
      expect(last_response.status).to eq(403)
    end

    it "rejects disallowed Host even when X-Forwarded-Host is allowlisted" do
      get "/", {}, { "HTTP_HOST" => "evil.example.com", "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com" }

      expect(last_response.status).to eq(403)
      expect(logger).to have_received(:warn).with(hash_including(event: "request_rejected", reason: "invalid_host"))
    end

    it "rejects malformed Host even when X-Forwarded-Host is allowlisted" do
      get "/", {}, { "HTTP_HOST" => "evil", "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com" }
      expect(last_response.status).to eq(403)
    end

    it "allows production Cloud Run Host with allowlisted last X-Forwarded-Host and a trusted chain" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "allows the forwarded-host fallback when only REMOTE_ADDR proves the trusted chain" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                     "REMOTE_ADDR" => "203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "rejects forged Cloud Run forwarded-host requests with no forwarded chain" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com" }
      expect(last_response.status).to eq(403)
      expect(logger).to have_received(:warn).with(hash_including(event: "request_rejected", reason: "invalid_host"))
    end

    it "rejects forwarded-host requests whose last forwarded entry is untrusted even if an earlier entry is trusted" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "203.0.113.99, 198.51.100.10" }
      expect(last_response.status).to eq(403)
    end

    it "normalizes an IPv4-mapped IPv6 rightmost entry when validating the chain" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "198.51.100.1, ::ffff:203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "ignores an invalid trailing forwarded entry after a trusted one" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "203.0.113.99, garbage" }
      expect(last_response.status).to eq(200)
    end

    it "falls back to a trusted REMOTE_ADDR when no forwarded entry parses" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "garbage",
                     "REMOTE_ADDR" => "203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    context "with an IPv6 trusted proxy network" do
      let(:trusted_proxy_cidrs) { ["2001:db8::/32"] }

      it "accepts a rightmost IPv6 entry inside the trusted network" do
        get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                       "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                       "HTTP_X_FORWARDED_FOR" => "2001:db8::1" }
        expect(last_response.status).to eq(200)
      end
    end

    it "rejects production Cloud Run Host with disallowed last X-Forwarded-Host" do
      get "/", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                     "HTTP_X_FORWARDED_HOST" => "other.example.com, evil.example.com" }
      expect(last_response.status).to eq(403)
    end

    it "tolerates malformed programmatic allowlist entries without crashing" do
      silent = described_class.new(inner_app, allowed_hosts: ["bad host", "schoolbell.example.com"])
      status, = silent.call("REQUEST_METHOD" => "GET", "PATH_INFO" => "/", "QUERY_STRING" => "",
                            "HTTP_HOST" => "schoolbell.example.com")
      expect(status).to eq(200)
    end

    it "rejects disallowed Host with 403" do
      get "/", {}, { "HTTP_HOST" => "evil.example.com" }

      expect(last_response.status).to eq(403)
      expect(logger).to have_received(:warn).with(hash_including(event: "request_rejected", reason: "invalid_host"))
    end

    it "rejects malformed Host syntax" do
      status, = app.call(rack_env("HTTP_HOST" => "bad host"))
      expect(status).to eq(403)
    end

    it "supports internal localhost with allowlisted X-Forwarded-Host and a trusted chain" do
      get "/", {}, { "HTTP_HOST" => "localhost:8080", "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                     "HTTP_X_FORWARDED_FOR" => "203.0.113.99" }
      expect(last_response.status).to eq(200)
    end

    it "tolerates nil logger on rejection" do
      silent_app = described_class.new(inner_app, allowed_hosts: ["schoolbell.example.com"])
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
      raising_logger = instance_double(Logger, warn: nil)
      allow(raising_logger).to receive(:warn).and_raise(StandardError, "log boom")
      raising_app = described_class.new(inner_app, logger: raising_logger)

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
