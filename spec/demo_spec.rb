# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe "SchoolBell /demo" do
  include Rack::Test::Methods
  include FakeDepsHelper

  let(:built) { build_test_deps }
  let(:deps) { built[0] }
  let(:app) { SchoolBell::App.rack_app(deps) }

  it "renders the interactive demo page with plain-English copy, compact cards, and filter controls" do
    get "/demo"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Demo mode")
    expect(last_response.body).to include("Zone Athletics Carnival")
    expect(last_response.body).to include("Double-check details")
    expect(last_response.body).to include("From newsletter")
    expect(last_response.body).to include("Skip remaining")
    expect(last_response.body).to include("Add to Calendar")
    expect(last_response.body).to include("Kindergarten")
    expect(last_response.body).to include("Year 1")
    expect(last_response.body).to include("Year 6")
    expect(last_response.body).not_to include("sample_newsletter.pdf")
    expect(last_response.body).not_to include("stateless HTMX")
  end

  it "handles stateless HTMX edit, approve, skip, restore, and skip_remaining actions with CSRF protection" do
    get "/demo"
    csrf = extract_csrf_token(last_response.body)

    post "/demo/notices/demo-1/edit",
         { "title" => "Updated Carnival", "start_date" => "2026-08-14", "all_day" => "1" },
         { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Updated Carnival")

    post "/demo/notices/demo-1/approve", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Added (demo)")

    post "/demo/notices/demo-1/skip", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("status-skipped")
    expect(last_response.body).to include("Undo")

    post "/demo/notices/demo-1/restore", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("status-pending")
    expect(last_response.body).to include("Add to Calendar")

    post "/demo/notices/skip_remaining", {}, { "HTTP_X_CSRF_TOKEN" => csrf, "HTTP_HX_REQUEST" => "true" }
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("status-skipped")
    expect(last_response.body).to include("Zone Athletics Carnival")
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
