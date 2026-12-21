# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe "SchoolBell /demo" do
  include_context "rack app with fake deps"

  it "renders the interactive demo page with plain-English copy, compact cards, and filter controls" do
    get "/demo"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Demo mode")
    expect(last_response.body).to include("<h2>Upcoming Events</h2>")
    expect(last_response.body).to include("Zone Athletics Carnival")
    expect(last_response.body).to include("Double-check details")
    expect(last_response.body).to include("From newsletter")
    expect(last_response.body).to include("Skip remaining")
    expect(last_response.body).to include("Add to Calendar")
    expect(last_response.body).to include("Year 6")
    expect(last_response.body).not_to include("data-year-chip")
    expect(last_response.body).not_to include("My kids' years:")
    expect(last_response.body).to include('data-status-filter="upcoming" aria-pressed="true"')
    expect(last_response.body).to include('data-status-filter="pending" aria-pressed="false"')
    expect(last_response.body).to include('data-status-filter="approved" aria-pressed="false"')
    expect(last_response.body).to include('data-status-filter="skipped" aria-pressed="false"')
    expect(last_response.body).to include('data-status-filter="past" aria-pressed="false"')
    expect(last_response.body).to include("Show upcoming events")
    expect(last_response.body).not_to include("sample_newsletter.pdf")
    expect(last_response.body).not_to include("stateless HTMX")
  end

  it "groups demo events under term-week dividers including the 2030 sample dates" do
    get "/demo"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Term 3 · Week 9")
    expect(last_response.body).to include("Term 3 · Week 10")
    expect(last_response.body).to include("Term 4 · Week 1")
  end

  it "shows For badges for the hardcoded demo children on demo events" do
    get "/demo"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("For Mia")
    expect(last_response.body).to include("For Jack")
  end

  it "keeps For badges on HTMX demo notice re-renders" do
    csrf = csrf_token_for("/demo")

    post_with_csrf("/demo/notices/demo-1/approve", csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("For Mia")
    expect(last_response.body).to include("For Jack")
  end

  it "includes multiple events well into the future and exactly one event in the past" do
    raw = JSON.parse(File.read(SchoolBell::AppHelpers::SAMPLE_JSON_PATH))
    dates = raw.fetch("events").map { |ev| Date.parse(ev.fetch("start_date")) }
    reference_today = Date.new(2026, 12, 21)

    past_dates = dates.select { |date| date < reference_today }
    future_dates = dates.select { |date| date > reference_today + 365 }

    expect(past_dates.size).to eq(1)
    expect(future_dates.size).to eq(dates.size - 1)
    expect(future_dates.size).to be >= 3
  end

  it "handles stateless HTMX edit, approve, skip, restore, and skip_remaining actions with CSRF protection" do
    csrf = csrf_token_for("/demo")

    post_with_csrf(
      "/demo/notices/demo-1/edit",
      { "title" => "Updated Carnival", "start_date" => "2026-08-14", "all_day" => "1" },
      csrf: csrf, htmx: true
    )
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Updated Carnival")

    post_with_csrf("/demo/notices/demo-1/approve", csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Added (demo)")

    post_with_csrf("/demo/notices/demo-1/skip", csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("status-skipped")
    expect(last_response.body).to include("Undo")

    post_with_csrf("/demo/notices/demo-1/restore", csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("status-pending")
    expect(last_response.body).to include("Add to Calendar")

    post_with_csrf("/demo/notices/skip_remaining", csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("status-skipped")
    expect(last_response.body).to include("Zone Athletics Carnival")
  end

  it "returns 404 for unknown demo notice IDs and 403 when CSRF token is missing" do
    csrf = csrf_token_for("/demo")

    post_with_csrf("/demo/notices/demo-999/approve", csrf: csrf)
    expect(last_response.status).to eq(404)

    post "/demo/notices/demo-1/approve", {}
    expect(last_response.status).to eq(403)
  end

  it "does not serve sample_extracted.json directly from public/" do
    get "/sample_extracted.json"

    expect(last_response.status).not_to eq(200)
  end

  it "scrubs invalid UTF-8 form values and array year_groups on edit without 500" do
    csrf = csrf_token_for("/demo")
    post_with_csrf(
      "/demo/notices/demo-1/edit",
      { "title" => "Book\xFF Week".b, "start_date" => "2026-08-14", "year_groups" => ["Year 1", "Year 2"] },
      csrf: csrf, htmx: true
    )
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Year 1")
    expect(last_response.body).to include("Year 2")
    expect(last_response.body).not_to include("[\"Year 1\"")
  end

  it "bounds oversized titles and comma-heavy year_groups on demo edit" do
    csrf = csrf_token_for("/demo")
    huge_title = "A" * 5000
    huge_year_groups = Array.new(200) { |i| "Year #{i}" }.join(",")

    post_with_csrf(
      "/demo/notices/demo-1/edit",
      {
        "title" => huge_title,
        "start_date" => "2026-08-14",
        "year_groups" => huge_year_groups
      },
      csrf: csrf, htmx: true
    )

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("A" * 200)
    expect(last_response.body).not_to include("A" * 201)
    expect(last_response.body).to include("Year 0")
    expect(last_response.body).not_to include("Year 199")
  end

  it "wraps date-tile and event-icon in .notice-media for responsive mobile card layout" do
    get "/demo"

    expect(last_response.status).to eq(200)
    media_pattern = %r{
      <div\s+class="notice-media">\s*
      <div\s+class="date-tile\b.*?</div>\s*
      <img\b[^>]*class="event-icon"[^>]*>\s*
      </div>
    }xm
    expect(last_response.body).to match(media_pattern)
  end

  it "configures container queries and removes duplicate .notice-row padding in notice-card.css" do
    css = File.read(File.expand_path("../public/css/notice-card.css", __dir__))

    expect(css).to include("container: notice-card / inline-size;")
    expect(css).to match(/\.notice-row\s*\{[^}]*padding:\s*0;/m)
    expect(css).not_to match(/\.notice-row\s*\{[^}]*padding:\s*0\.85rem 1rem;/m)
  end

  it "renders the interactive demo routines page with term dates inferred from the newsletter" do
    get "/demo/routines"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Demo mode")
    expect(last_response.body).to include("data-routine-status-filter=\"all\"")
    expect(last_response.body).to include("Sports Days")
    expect(last_response.body).to include("Library Day")
    expect(last_response.body).to include("Term 4")
    expect(last_response.body).to include("12 Oct")
    expect(last_response.body).to include("18 Dec")
  end

  it "groups demo routines under the pinned Term 4 2026 divider" do
    get "/demo/routines"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include('data-term-divider="term-2026-4"')
    expect(last_response.body).to include("Term 4 · 2026")
    expect(last_response.body).to include("12 Oct – 18 Dec 2026")
    expect(last_response.body).to include('data-term-key="term-2026-4"')
  end

  it "highlights the demo routines divider as current inside Term 4 2026" do
    allow(Date).to receive(:today).and_return(Date.new(2026, 11, 2))

    get "/demo/routines"

    expect(last_response.status).to eq(200)
    expect(last_response.body)
      .to match(/class="week-divider is-current-week"[^>]*data-term-divider="term-2026-4"/)
  end

  it "keeps term data attrs on the demo routine card returned by HTMX skip" do
    csrf = csrf_token_for("/demo/routines")

    post_with_csrf("/demo/routines/demo-r-1/skip", {}, csrf: csrf, htmx: true)

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("notice-card-skipped")
    expect(last_response.body).to include('data-term-key="term-2026-4"')
    expect(last_response.body).to include('data-term-label="Term 4 · 2026"')
  end

  it "shows For badges for the hardcoded demo children on demo routines" do
    get "/demo/routines"

    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("For Mia")
    expect(last_response.body).to include("For Jack")
  end

  it "handles stateless HTMX sync, edit, skip, restore, and delete on /demo/routines" do
    csrf = csrf_token_for("/demo/routines")

    post_with_csrf("/demo/routines/demo-r-1/sync", {}, csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Added (demo)")

    post_with_csrf("/demo/routines/demo-r-1/skip", {}, csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("notice-card-skipped")
    expect(last_response.body).to include("Undo")

    post_with_csrf("/demo/routines/demo-r-1/restore", {}, csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Add to Calendar")

    post_with_csrf(
      "/demo/routines/demo-r-1/edit",
      { "title" => "Updated Sports Days", "days_of_week" => %w[MO WE], "reminder_time" => "07:15" },
      csrf: csrf, htmx: true
    )
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("Updated Sports Days")
    expect(last_response.body).to include("07:15")

    post_with_csrf("/demo/routines/demo-r-1/delete", {}, csrf: csrf, htmx: true)
    expect(last_response.status).to eq(200)
    expect(last_response.body).to eq("")

    post_with_csrf("/demo/routines/demo-r-1/delete", {}, csrf: csrf)
    expect(last_response.status).to eq(302)
    expect(last_response.headers["location"]).to end_with("/demo/routines")

    post_with_csrf("/demo/routines", { "title" => "Music" }, csrf: csrf)
    expect(last_response.status).to eq(302)
    expect(last_response.headers["location"]).to end_with("/demo/routines")

    post_with_csrf("/demo/routines/demo-r-999/sync", {}, csrf: csrf)
    expect(last_response.status).to eq(404)
  end
end
