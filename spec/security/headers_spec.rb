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

  # During a deploy the old version still answers some requests. If it were asked
  # for a new page's stylesheet, a cached answer would leave the old styles in
  # place for a day, so a version this instance doesn't have is never kept.
  it "says how long each answer may be kept" do
    digest = SchoolBell::Security::StaticAssets::DIGESTS.fetch("/css/base.css")
    hour = ["public, max-age=3600, s-maxage=86400", nil]
    year = ["public, max-age=31536000, immutable, s-maxage=86400", nil]
    never = ["no-store, private", "no-cache"]
    css = "/css/base.css"
    cases = {
      "plain file" => [css, "", 200, hour],
      "double slash" => ["//css//base.css", "", 200, hour],
      "this version" => [css, "v=#{digest}&other=1", 200, year],
      "double slash, this version" => ["//css//base.css", "v=#{digest}", 200, year],
      "another version" => [css, "v=deadbeef0000", 200, never],
      "empty version" => [css, "v=", 200, never],
      "unreadable version" => [css, "v=%zz", 200, never],
      "this version first" => [css, "v=#{digest}&v=wrong", 200, year],
      "this version second" => [css, "v=wrong&v=#{digest}", 200, never],
      "another query" => [css, "other=1", 200, hour],
      "unchanged file" => [css, "", 304, hour],
      "unchanged, this version" => [css, "v=#{digest}", 304, year],
      "part of a file" => [css, "", 206, hour],
      "part, this version" => [css, "v=#{digest}", 206, year],
      "not found" => [css, "", 404, never],
      "unknown file" => ["/css/does-not-exist.css", "", 200, never],
      "a page" => ["/events", "", 200, never],
      "a page, unchanged" => ["/events", "", 304, never],
      "a page with a version" => ["/", "v=deadbeef0000", 200, never]
    }

    results = cases.transform_values do |(path, query, status, _)|
      answering = described_class.new(->(_env) { [status, {}, []] })
      _, headers, = answering.call({ "PATH_INFO" => path, "QUERY_STRING" => query })
      headers.values_at("cache-control", "pragma")
    end

    expect(results).to eq(cases.transform_values(&:last))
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
end
