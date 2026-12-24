# frozen_string_literal: true

require "nokogiri"
require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe "Server-rendered UI contracts" do
  include_context "rack app with fake deps"

  it "renders the layout shell, stylesheets, and ordered deferred scripts" do
    get "/demo"

    expect(last_response.status).to eq(200)
    body = last_response.body
    expect(body).to include(%(<meta name="htmx-config" content='{"includeIndicatorStyles": false))

    stylesheets = body.scan(/<link rel="stylesheet" href="([^"]+)">/).flatten
    expect(stylesheets.map { |src| src.split("?").first }).to eq(
      ["/css/base.css", "/css/header.css", "/css/components.css", "/css/guide.css",
       "/css/newsletters.css", "/css/toolbar.css", "/css/notice-list.css", "/css/notice-card.css",
       "/css/edit-drawer.css",
       "/css/merge-dialog.css", "/css/forms.css"]
    )

    scripts = body.scan(%r{<script src="([^"]+)" defer></script>}).flatten
    expect(scripts.map { |src| src.split("?").first }).to eq(
      ["/htmx.min.js", "/js/search.js", "/js/filters.js", "/js/merge-dialog.js", "/js/routines.js",
       "/js/own-changes.js", "/js/busy-forms.js", "/js/app.js"]
    )
    expect(scripts).to all(include("?v="))
  end

  it "renders demo list and toolbar filter attrs" do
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
  end

  it "renders authenticated merge data attributes" do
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
    expect(body).to include('data-merge-time="All day"')
  end

  it "tells a screen reader the date, which the tile hides from it" do
    sign_in_via_callback(mocks[:oauth])
    next_year = Date.today.year + 1
    seed_notice("a" * 64, start_date: "#{next_year}-03-17")
    seed_notice("b" * 64, start_date: nil)

    page = Nokogiri::HTML5(get("/events").body)
    page.css("[aria-hidden=true]").each(&:remove)
    expect(page.at_css("#notice-#{"a" * 64} .notice-meta").text).to include("17 Mar #{next_year}")
    expect(page.at_css("#notice-#{"b" * 64} .notice-meta").text).to include("Date not set")
  end

  it "leaves the newsletter quote out of the edit form when there isn't one" do
    sign_in_via_callback(mocks[:oauth])
    seed_notice("a" * 64, start_date: "2030-03-17", source_quote: "")

    expect(get("/events").body).not_to include("From newsletter")
  end

  it "limits every date box, so a year typed as 27 is not saved as the year 27" do
    sign_in_via_callback(mocks[:oauth])
    seed_notice("a" * 64, start_date: "2030-02-09")

    date_boxes = ["/events", "/routines"].flat_map { |path| get(path).body.scan(/<input [^>]*type="date"[^>]*>/) }
    expect(date_boxes.size).to eq(5)
    expect(date_boxes).to all(include('min="2000-01-01" max="2099-12-31"'))
  end

  it "renders routine status filter and count keys" do
    sign_in_via_callback(mocks[:oauth])

    get "/routines"
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("data-routine-status-filter")
    expect(last_response.body).to match(/data-routine-count="active"[^>]*>\s*0\s*</)
  end
end
