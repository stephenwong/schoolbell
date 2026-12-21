# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe "Server-rendered UI contracts" do
  include_context "rack app with fake deps"

  it "renders today ISO, filter attrs, and ordered deferred scripts in the layout" do
    get "/demo"

    expect(last_response.status).to eq(200)
    body = last_response.body
    today = Date.today.iso8601
    expect(body).to include(%(id="notice-list"))
    expect(body).to include(%(data-today-iso="#{today}"))
    expect(body).to include('data-status-filter="upcoming" aria-pressed="true"')
    expect(body).to include("data-sort-toggle")
    expect(body).to include('data-label-asc="Date: Soonest')
    expect(body).to include('data-label-desc="Date: Latest')
    expect(body).to include("data-week-key=")
    expect(body).to include("data-week-label=")
    expect(body).to include("data-week-range=")
    expect(body).to include("data-year-groups=")
    expect(body).to include("data-action-required=")
    expect(body).to include("data-needs-review=")
    expect(body).to include(%(<meta name="htmx-config" content='{"includeIndicatorStyles": false))

    scripts = body.scan(%r{<script src="([^"]+)" defer></script>}).flatten
    expect(scripts.map { |src| src.split("?").first }).to eq(
      ["/htmx.min.js", "/js/filters.js", "/js/merge-dialog.js", "/js/app.js"]
    )
    expect(scripts).to all(include("?v="))
  end

  it "renders authenticated merge data attributes and routine count keys" do
    sign_in_via_callback(mocks[:oauth])
    seed_notice
    get "/events"

    expect(last_response.status).to eq(200)
    body = last_response.body
    expect(body).to include("data-merge-fp=")
    expect(body).to include("data-merge-title=")
    expect(body).to include("data-merge-date=")
    expect(body).to include("data-merge-location=")
    expect(body).to include("data-merge-status=")
    expect(body).not_to include("data-merge-time=")

    get "/routines"
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("data-routine-status-filter")
    expect(last_response.body).to match(/data-routine-count="all"[^>]*>\s*0\s*</)
  end
end
