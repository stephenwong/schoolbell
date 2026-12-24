# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/headers"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::Headers do
  include Rack::Test::Methods
  include RackMiddlewareHelpers

  let(:inner_app) { pass_through_app }
  let(:app) { described_class.new(inner_app) }

  def raising_headers_app(logger: nil)
    kwargs = logger ? { logger: logger } : {}
    described_class.new(->(_env) { raise StandardError, "boom" }, **kwargs)
  end

  def expect_decorated_500(status, headers, body) # rubocop:disable Naming/VariableNumber
    expect(status).to eq(500)
    expect(body.join).to eq("Internal Server Error")
    expect(headers["content-security-policy"]).to include("default-src 'self'")
    expect(headers["cache-control"]).to eq("no-store, private")
  end

  it "sets strict CSP and security headers on responses" do
    get "/"

    csp = last_response.headers["content-security-policy"]
    aggregate_failures do
      expect(last_response.status).to eq(200)
      [
        "default-src 'self'",
        "frame-ancestors 'none'",
        "frame-src 'none'",
        "worker-src 'none'",
        "media-src 'none'",
        "manifest-src 'none'",
        "script-src 'self'",
        "object-src 'none'",
        "base-uri 'none'",
        "form-action 'self'",
        "upgrade-insecure-requests"
      ].each do |directive|
        expect(csp).to include(directive)
      end
    end
    expect(csp).not_to include("unsafe-inline")
    expect(last_response.headers["x-frame-options"]).to eq("DENY")
    expect(last_response.headers["x-content-type-options"]).to eq("nosniff")
    expect(last_response.headers["x-permitted-cross-domain-policies"]).to eq("none")
    expect(last_response.headers["strict-transport-security"]).to eq("max-age=63072000; includeSubDomains")
    expect(last_response.headers["referrer-policy"]).to eq("no-referrer")
    expect(last_response.headers["permissions-policy"])
      .to eq("camera=(), microphone=(), geolocation=(), payment=()")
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

  it "sets public cache headers on 200 responses for duplicate-slash static asset paths" do
    status, headers, = app.call({ "PATH_INFO" => "//css//base.css" })

    expect(status).to eq(200)
    expect(headers["cache-control"]).to eq("public, max-age=3600, s-maxage=86400")
    expect(headers["pragma"]).to be_nil
  end

  it "serves immutable long cache when ?v= matches the asset's current digest" do
    digest = SchoolBell::Security::StaticAssets::DIGESTS.fetch("/css/base.css")

    get "/css/base.css?v=#{digest}&other=1"

    expect(last_response.status).to eq(200)
    expect(last_response.headers["cache-control"])
      .to eq("public, max-age=31536000, immutable, s-maxage=86400")
    expect(last_response.headers["pragma"]).to be_nil
  end

  it "sends the same cache headers for an unchanged file (304) and part of a file (206)" do
    digest = SchoolBell::Security::StaticAssets::DIGESTS.fetch("/css/base.css")
    expected = {
      ["/css/base.css", ""] => "public, max-age=3600, s-maxage=86400",
      ["/css/base.css", "v=#{digest}"] => "public, max-age=31536000, immutable, s-maxage=86400",
      ["/events", ""] => "no-store, private"
    }

    [304, 206].product(expected.to_a).each do |status, ((path, query), cache_control)|
      app = described_class.new(->(_env) { [status, {}, []] })
      _status, headers, = app.call({ "PATH_INFO" => path, "QUERY_STRING" => query })
      expect(headers["cache-control"]).to eq(cache_control)
    end
  end

  it "serves immutable long cache for duplicate-slash paths with a matching ?v=" do
    digest = SchoolBell::Security::StaticAssets::DIGESTS.fetch("/css/base.css")
    status, headers, = app.call({ "PATH_INFO" => "//css//base.css", "QUERY_STRING" => "v=#{digest}" })

    expect(status).to eq(200)
    expect(headers["cache-control"]).to eq("public, max-age=31536000, immutable, s-maxage=86400")
  end

  # During a deploy the old version still answers some requests. If it were asked
  # for a new page's stylesheet, a cached answer would leave the old styles in
  # place for a day.
  it "stops anything keeping a file under a version this instance doesn't have" do
    ["/css/base.css?v=deadbeef0000", "/css/base.css?v=", "/?v=deadbeef0000"].each do |address|
      get address
      expect(last_response.headers["cache-control"]).to eq("no-store, private"), address
      expect(last_response.headers["pragma"]).to eq("no-cache"), address
    end
  end

  it "keeps the 1-hour cache for a query that names no version" do
    get "/css/base.css?other=1"

    expect(last_response.headers["cache-control"]).to eq("public, max-age=3600, s-maxage=86400")
  end

  it "serves the file (not a 500) when the version can't be read" do
    status, headers, = app.call({ "PATH_INFO" => "/css/base.css", "QUERY_STRING" => "v=%zz" })

    expect(status).to eq(200)
    expect(headers["cache-control"]).to eq("no-store, private")
  end

  it "uses the first ?v= value when the parameter is repeated" do
    digest = SchoolBell::Security::StaticAssets::DIGESTS.fetch("/css/base.css")

    get "/css/base.css?v=#{digest}&v=wrong"
    expect(last_response.headers["cache-control"])
      .to eq("public, max-age=31536000, immutable, s-maxage=86400")

    get "/css/base.css?v=wrong&v=#{digest}"
    expect(last_response.headers["cache-control"]).to eq("no-store, private")
  end

  it "decorates a fallback 500 with query strings present without touching cache matching" do
    digest = SchoolBell::Security::StaticAssets::DIGESTS.fetch("/css/base.css")
    status, headers, body = raising_headers_app.call(
      { "PATH_INFO" => "/css/base.css", "QUERY_STRING" => "v=#{digest}" }
    )

    expect_decorated_500(status, headers, body)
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
    raising_app = raising_headers_app(logger: logger)

    status, headers, body = raising_app.call({ "PATH_INFO" => "/" })

    expect_decorated_500(status, headers, body)
    expect(logger).to have_received(:error).once
  end

  it "still returns a decorated 500 when the logger itself raises" do
    logger = raising_logger(:error)
    raising_app = raising_headers_app(logger: logger)

    status, headers, body = raising_app.call({ "PATH_INFO" => "/" })

    expect_decorated_500(status, headers, body)
  end

  it "decorates a fallback 500 when the inner app raises and no logger is configured" do
    raising_app = raising_headers_app

    status, headers, body = raising_app.call({ "PATH_INFO" => "/" })

    expect_decorated_500(status, headers, body)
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
