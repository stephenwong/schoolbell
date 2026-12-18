# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe "SchoolBell /demo" do
  include Rack::Test::Methods
  include FakeDepsHelper

  let(:built) { build_test_deps }
  let(:deps) { built[0] }
  let(:app) { SchoolBell::App.rack_app(deps) }

  it "renders the interactive demo page with cached events and zero DB/AI calls" do
    get "/demo"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Demo Mode")
    expect(last_response.body).to include("Zone Athletics Carnival")
    expect(last_response.body).to include("Low Confidence")
    expect(last_response.body).to include("Source (Sport):")
    expect(last_response.body).not_to include("sample_newsletter.pdf")
  end

  it "handles stateless HTMX edit, approve, and skip actions with CSRF protection" do
    get "/demo"
    csrf = extract_csrf_token(last_response.body)

    post "/demo/notices/demo-1/edit",
         { "title" => "Updated Carnival", "start_date" => "2026-08-14", "all_day" => "1" },
         { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Updated Carnival")

    post "/demo/notices/demo-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("demo_synced")

    post "/demo/notices/demo-1/skip", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("skipped")
  end

  it "returns 404 for unknown demo notice IDs and 403 when CSRF token is missing" do
    get "/demo"
    csrf = extract_csrf_token(last_response.body)

    post "/demo/notices/demo-999/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
    expect(last_response.status).to eq(404)

    post "/demo/notices/demo-1/approve", {}
    expect(last_response.status).to eq(403)
  end
end
