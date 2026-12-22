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

  # No browser harness in this repo: JS behaviour is pinned by static-content
  # contracts on the shipped files, following the filters.js precedent in
  # admin_newsletters_spec.rb.
  describe "static JS contracts" do
    let(:app_js) { File.read(File.expand_path("../public/js/app.js", __dir__)) }
    let(:filters_js) { File.read(File.expand_path("../public/js/filters.js", __dir__)) }

    it "re-runs post-swap cleanup from afterRequest for empty 2xx deletes (#36)" do
      expect(app_js).to include("htmx:afterRequest")
      expect(app_js).to include("runPostSwapCleanup")
      expect(app_js.scan("runPostSwapCleanup(event)").size).to be >= 2
      expect(app_js).to include('xhr.responseText.trim() !== ""')
      expect(app_js).to match(/xhr\.status < 200 \|\| xhr\.status >= 300/)
    end

    it "clears stale HTMX error banners in the afterRequest empty-2xx branch (#124)" do
      after_request = app_js[/htmx:afterRequest.*?runPostSwapCleanup\(event\);/m].to_s
      expect(after_request).not_to be_empty
      expect(after_request).to include("clearHtmxErrors()")
      expect(after_request.index("clearHtmxErrors()")).to be < after_request.index("runPostSwapCleanup(event)")
    end

    it "clears stale HTMX error banners at the top of afterSwap on success (#124)" do
      after_swap = app_js[/htmx:afterSwap.*?runPostSwapCleanup\(event\);/m].to_s
      expect(after_swap).not_to be_empty
      expect(after_swap).to include("xhr.status < 400")
      expect(after_swap.index("clearHtmxErrors()")).to be < after_swap.index("runPostSwapCleanup(event)")
      expect(app_js).to include('querySelectorAll("[data-htmx-error]")')
    end

    it "places HTMX errors inside the open merge dialog after clearing document-wide (#74)" do
      show_error = app_js[/function showHtmxError\(message\) \{.*?\n  \}/m].to_s
      expect(show_error).not_to be_empty
      expect(show_error.index("clearHtmxErrors()")).to be < show_error.index("merge-dialog")
      expect(show_error).to include("dialog.open")
      expect(show_error).to include("[data-merge-dialog-body]")
    end

    it "guards routine weekday submits client-side with the server wording (#70)" do
      expect(app_js).to include('input[name="days_of_week[]"]')
      expect(app_js).to include("Select at least one weekday for the routine")
      expect(app_js).to include("alert alert-danger")
      expect(app_js).to include("data-routine-weekday-error")
      expect(app_js).to include(".day-picker-fieldset")
    end

    it "registers the submit guard in capture phase and stops propagation on invalid weekday submits" do
      submit_handler = app_js[/document\.addEventListener\("submit", function \(event\) \{.*?\}, true\);/m].to_s
      expect(submit_handler).not_to be_empty
      weekday_guard = submit_handler[/if \(checkedDays\.length === 0\) \{.*?\}/m].to_s
      expect(weekday_guard).not_to be_empty
      expect(weekday_guard).to include("event.preventDefault()")
      expect(weekday_guard).to include("event.stopPropagation()")
      expect(weekday_guard.index("event.preventDefault()"))
        .to be < weekday_guard.index("event.stopPropagation()")
      # Valid submits still fall through to the busy-form marking in the same handler.
      expect(submit_handler).to include("data-busy-form")
      expect(submit_handler).to include("data-busy-active")
      expect(submit_handler.index("checkedDays.length === 0"))
        .to be < submit_handler.index('setAttribute("data-busy-active", "true")')
    end

    it "uses trimmed plain responseText as the responseError banner message (#70)" do
      handler = app_js[/htmx:responseError.*?showHtmxError\(message\);/m].to_s
      expect(handler).not_to be_empty
      expect(handler).to include("responseText")
      expect(handler).to include(".trim()")
      expect(handler).to include('charAt(0) !== "<"')
    end

    it "applies year mismatch in routine filtering and counts (#73)" do
      expect(app_js).to include("data-year-groups")
      expect(app_js).to include("data-default-years")
      expect(app_js).to include("data-show-all-years")
      filter_body = app_js[/function applyRoutineStatusFilter.*?function routineCardTitle/m].to_s
      expect(filter_body).to include("yearMismatch")
      counts_body = app_js[/function syncRoutineCounts\(\) \{.*\n  \}\n\}\)/m].to_s
      expect(counts_body).to include("routineCardMatchesYears")
    end

    it "lowercases both titles in the client title sort (#125)" do
      expect(filters_js).to include("titleA = titleA.trim().toLowerCase();")
      expect(filters_js).to include("titleB = titleB.trim().toLowerCase();")
    end
  end
end
