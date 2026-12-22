# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/headers"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::Headers do
  include Rack::Test::Methods
  include RackMiddlewareHelpers

  let(:inner_app) { pass_through_app }
  let(:app) { described_class.new(inner_app) }

  it "sets strict CSP and security headers on responses" do
    get "/"

    expect(last_response.status).to eq(200)
    expect(last_response.headers["content-security-policy"]).to include("default-src 'self'")
    expect(last_response.headers["content-security-policy"]).to include("frame-ancestors 'none'")
    expect(last_response.headers["content-security-policy"]).to include("frame-src 'none'")
    expect(last_response.headers["content-security-policy"]).to include("worker-src 'none'")
    expect(last_response.headers["content-security-policy"]).to include("media-src 'none'")
    expect(last_response.headers["content-security-policy"]).to include("manifest-src 'none'")
    expect(last_response.headers["content-security-policy"]).to include("script-src 'self'")
    expect(last_response.headers["content-security-policy"]).to include("object-src 'none'")
    expect(last_response.headers["content-security-policy"]).to include("base-uri 'none'")
    expect(last_response.headers["content-security-policy"]).to include("form-action 'self'")
    expect(last_response.headers["content-security-policy"]).to include("upgrade-insecure-requests")
    expect(last_response.headers["content-security-policy"]).not_to include("unsafe-inline")
    expect(last_response.headers["x-frame-options"]).to eq("DENY")
    expect(last_response.headers["x-content-type-options"]).to eq("nosniff")
    expect(last_response.headers["x-permitted-cross-domain-policies"]).to eq("none")
    expect(last_response.headers["strict-transport-security"]).to include("max-age=")
    expect(last_response.headers["referrer-policy"]).to eq("no-referrer")
    expect(last_response.headers["permissions-policy"]).to include("camera=()")
    expect(last_response.headers["cross-origin-opener-policy"]).to eq("same-origin")
    expect(last_response.headers["cross-origin-resource-policy"]).to eq("same-origin")
    expect(last_response.headers["cache-control"]).to eq("no-store, private")
    expect(last_response.headers["pragma"]).to eq("no-cache")
  end

  it "sets public cache headers on 200 responses for allowlisted static assets" do
    get "/css/base.css"

    expect(last_response.status).to eq(200)
    expect(last_response.headers["cache-control"]).to eq("public, max-age=3600, s-maxage=86400")
    expect(last_response.headers["pragma"]).to be_nil
  end

  it "does not mutate downstream headers and tolerates frozen downstream hashes" do
    shared = { "content-type" => "text/plain" }
    shared_app = described_class.new(->(_env) { [200, shared, ["ok"]] })
    status, headers, = shared_app.call({ "PATH_INFO" => "/" })
    expect(status).to eq(200)
    expect(shared).to eq({ "content-type" => "text/plain" })
    expect(headers["content-security-policy"]).to include("default-src 'self'")

    frozen = { "content-type" => "text/plain" }.freeze
    frozen_app = described_class.new(->(_env) { [200, frozen, ["ok"]] })
    status, headers, = frozen_app.call({ "PATH_INFO" => "/" })
    expect(status).to eq(200)
    expect(headers["x-frame-options"]).to eq("DENY")
    expect(frozen).to eq({ "content-type" => "text/plain" })
  end

  it "decorates a fallback 500 when the inner app raises and logs exactly once" do
    logger = instance_double(Logger, error: nil)
    raising_app = described_class.new(->(_env) { raise StandardError, "boom" }, logger: logger)

    status, headers, body = raising_app.call({ "PATH_INFO" => "/" })

    expect(status).to eq(500)
    expect(body.join).to eq("Internal Server Error")
    expect(headers["content-security-policy"]).to include("default-src 'self'")
    expect(headers["cache-control"]).to eq("no-store, private")
    expect(logger).to have_received(:error).once
  end

  it "still returns a decorated 500 when the logger itself raises" do
    logger = instance_double(Logger, error: nil)
    allow(logger).to receive(:error).and_raise(StandardError, "log boom")
    raising_app = described_class.new(->(_env) { raise StandardError, "boom" }, logger: logger)

    status, headers, = raising_app.call({ "PATH_INFO" => "/" })

    expect(status).to eq(500)
    expect(headers["content-security-policy"]).to include("default-src 'self'")
  end

  it "decorates a fallback 500 when the inner app raises and no logger is configured" do
    raising_app = described_class.new(->(_env) { raise StandardError, "boom" })

    status, headers, = raising_app.call({ "PATH_INFO" => "/" })

    expect(status).to eq(500)
    expect(headers["content-security-policy"]).to include("default-src 'self'")
  end

  it "propagates non-StandardError exceptions such as Interrupt" do
    raising_app = described_class.new(->(_env) { raise Interrupt })

    expect { raising_app.call({ "PATH_INFO" => "/" }) }.to raise_error(Interrupt)
  end

  it "forces no-store cache headers on non-200 or non-allowlisted responses under /css/" do
    not_found_app = described_class.new(->(_env) { [404, { "content-type" => "text/plain" }, ["not found"]] })
    status, headers, = not_found_app.call({ "PATH_INFO" => "/css/base.css" })
    expect(status).to eq(404)
    expect(headers["cache-control"]).to eq("no-store, private")
    expect(headers["pragma"]).to eq("no-cache")

    get "/css/does-not-exist.css"
    expect(last_response.status).to eq(200)
    expect(last_response.headers["cache-control"]).to eq("no-store, private")
    expect(last_response.headers["pragma"]).to eq("no-cache")
  end
end
