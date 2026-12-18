# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/headers"

RSpec.describe SchoolBell::Security::Headers do
  include Rack::Test::Methods

  let(:inner_app) { ->(_env) { [200, { "content-type" => "text/plain" }, ["ok"]] } }
  let(:app) { described_class.new(inner_app) }

  it "sets strict CSP and security headers on responses" do
    get "/"

    expect(last_response.status).to eq(200)
    expect(last_response.headers["content-security-policy"]).to include("default-src 'self'")
    expect(last_response.headers["content-security-policy"]).to include("frame-ancestors 'none'")
    expect(last_response.headers["content-security-policy"]).not_to include("unsafe-inline")
    expect(last_response.headers["x-frame-options"]).to eq("DENY")
    expect(last_response.headers["x-content-type-options"]).to eq("nosniff")
    expect(last_response.headers["strict-transport-security"]).to include("max-age=")
    expect(last_response.headers["referrer-policy"]).to eq("no-referrer")
  end
end
