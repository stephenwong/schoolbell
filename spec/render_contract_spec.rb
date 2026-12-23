# frozen_string_literal: true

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
      ["/css/base.css", "/css/header.css", "/css/components.css", "/css/newsletters.css",
       "/css/toolbar.css", "/css/notice-list.css", "/css/notice-card.css", "/css/edit-drawer.css",
       "/css/merge-dialog.css", "/css/forms.css"]
    )

    scripts = body.scan(%r{<script src="([^"]+)" defer></script>}).flatten
    expect(scripts.map { |src| src.split("?").first }).to eq(
      ["/htmx.min.js", "/js/filters.js", "/js/merge-dialog.js", "/js/routines.js", "/js/busy-forms.js", "/js/app.js"]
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
    expect(body).not_to include("data-merge-time=")
  end

  it "renders routine status filter and count keys" do
    sign_in_via_callback(mocks[:oauth])

    get "/routines"
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include("data-routine-status-filter")
    expect(last_response.body).to match(/data-routine-count="active"[^>]*>\s*0\s*</)
  end

  # No browser harness in this repo: JS behaviour is pinned by static-content
  # contracts on the shipped files.
  describe "static JS contracts" do
    let(:app_js) { File.read(File.expand_path("../public/js/app.js", __dir__)) }
    let(:filters_js) { File.read(File.expand_path("../public/js/filters.js", __dir__)) }
    let(:routines_js) { File.read(File.expand_path("../public/js/routines.js", __dir__)) }
    let(:busy_js) { File.read(File.expand_path("../public/js/busy-forms.js", __dir__)) }
    let(:merge_js) { File.read(File.expand_path("../public/js/merge-dialog.js", __dir__)) }

    def js_slice(source, regex, label)
      slice = source[regex]
      raise "missing or empty JS slice: #{label}" if slice.nil? || slice.empty?

      slice
    end

    def expect_ordered(slice, *fragments)
      indices = fragments.map do |fragment|
        index = slice.index(fragment)
        raise "missing fragment #{fragment.inspect} in JS slice" if index.nil?

        index
      end
      indices.each_cons(2) do |previous, current|
        expect(current).to be > previous
      end
    end

    it "re-runs post-swap cleanup from afterRequest for empty 2xx deletes (#36)" do
      expect(app_js).to include("htmx:afterRequest")
      expect(app_js).to include("runPostSwapCleanup")
      expect(app_js.scan("runPostSwapCleanup(event)").size).to be >= 2
      expect(app_js).to include('xhr.responseText.trim() !== ""')
      expect(app_js).to match(/xhr\.status < 200 \|\| xhr\.status >= 300/)
    end

    it "pins BL-027 deep-link tab reading, hash reveal, and newsletter dropdown contracts in the shipped JS" do
      expect(filters_js).to include("function readTabParam(allowed)")
      expect(filters_js).to include("function scrollAndHighlight(el)")
      expect(filters_js).to include("readTabParam: readTabParam")
      expect(filters_js).to include("scrollAndHighlight: scrollAndHighlight")

      init = js_slice(filters_js, /function initFilters\(\) \{.*?\n  \}/m, "initFilters")
      expect_ordered(init, "readTabParam(STATUS_FILTERS)", "setStatusFilter(", "applyFilters()", "revealHashTarget()")

      reveal = js_slice(filters_js, /function revealHashTarget\(\) \{.*?\n  \}/m, "revealHashTarget")
      expect(reveal).to include('"#notice-"')
      expect(reveal).to include("hidePastSkipped = false")
      first_apply = reveal.index("applyFilters()")
      clear_years = reveal.index("selectedYears = []")
      second_apply = reveal.index("applyFilters()", first_apply + 1)
      expect(clear_years).to be > first_apply
      expect(second_apply).to be > clear_years
      expect(reveal).to include("scrollAndHighlight(target)")

      expect(routines_js).to include("filters.readTabParam(ROUTINE_STATUS_KEYS)")
      init_routines = js_slice(routines_js, /function initRoutines\(\) \{.*?\n  \}/m, "initRoutines")
      expect_ordered(init_routines, "applyRoutineStatusFilter(initialTab)", "revealRoutineHashTarget()")
      reveal_routine = js_slice(routines_js, /function revealRoutineHashTarget\(\) \{.*?\n  \}/m,
                                "revealRoutineHashTarget")
      expect(reveal_routine).to include('"#routine-"')
      expect(reveal_routine).to include("reloadShowingAllYears()")
      expect(routines_js).to include("window.location.href")
      expect(routines_js).to include("window.location.hash")
      expect(routines_js).to include('params.set("all", "1")')
      expect(routines_js).to include("data-routine-clear-filters")
      expect(routines_js).to include('applyRoutineStatusFilter("active")')
      expect(routines_js).to include('params.delete("tab")')

      expect(app_js).to include("function toggleNewsletterRow(btn, forceOpen)")
      expect(app_js).to include("function initNewsletters()")
      expect(app_js).to include('closest("[data-newsletter-toggle]")')
      # BL-030: the pill is a native <button>, so the span Enter/Space
      # handlers are gone and header clicks are confined to the header grid.
      expect(app_js).not_to include('event.key === "Enter"')
      expect(app_js).not_to include('event.key === " "')
      expect(app_js).not_to include('.newsletter-row[data-has-items="true"]')
      expect(app_js).to include('closest(".nl-header-grid")')
      expect(app_js).to include('\'.nl-card[data-has-items="true"]\'')
      expect(app_js).to include("initNewsletters();")
      init_newsletters = js_slice(app_js, /function initNewsletters\(\) \{.*?\n  \}/m, "initNewsletters")
      expect(init_newsletters).to include('"#nl-"')
      expect(init_newsletters).to include("filters.scrollAndHighlight(row)")
    end

    it "clears stale HTMX error banners in the afterRequest empty-2xx branch (#124)" do
      after_request = js_slice(app_js, /htmx:afterRequest.*?runPostSwapCleanup\(event\);/m, "htmx:afterRequest handler")
      expect(after_request).to include("clearHtmxErrors()")
      expect_ordered(after_request, "clearHtmxErrors()", "runPostSwapCleanup(event)")
    end

    it "clears stale HTMX error banners at the top of afterSwap on success (#124)" do
      after_swap = js_slice(app_js, /htmx:afterSwap.*?runPostSwapCleanup\(event\);/m, "htmx:afterSwap handler")
      expect(after_swap).to include("xhr.status < 400")
      expect_ordered(after_swap, "clearHtmxErrors()", "runPostSwapCleanup(event)")
      expect(app_js).to include('querySelectorAll("[data-htmx-error]")')
    end

    it "places HTMX errors inside the open merge dialog after clearing document-wide (#74)" do
      show_error = js_slice(app_js, /function showHtmxError\(message\) \{.*?\n  \}/m, "showHtmxError")
      expect(show_error).to include('filters.createAlert(message, "data-htmx-error", "true")')
      expect_ordered(show_error, "clearHtmxErrors()", "merge-dialog")
      expect(show_error).to include("dialog.open")
      expect(show_error).to include("[data-merge-dialog-body]")
    end

    it "guards routine weekday submits client-side with the server wording (#70)" do
      expect(busy_js).to include('input[name="days_of_week[]"]')
      expect(busy_js).to include("Select at least one weekday for the routine")
      expect(filters_js).to include("alert alert-danger")
      expect(busy_js).to include('filters.createAlert("Select at least one weekday for the routine", ' \
                                 '"data-routine-weekday-error", "true")')
      expect(busy_js).to include("filters.removeElements([existing])")
      expect(busy_js).to include("data-routine-weekday-error")
      expect(busy_js).to include(".day-picker-fieldset")
    end

    it "registers the submit guard in capture phase and stops propagation on invalid weekday submits" do
      submit_handler = js_slice(busy_js, /document\.addEventListener\("submit", function \(event\) \{.*?\}, true\);/m,
                                "busy submit handler")
      weekday_guard = js_slice(busy_js, /function guardRoutineWeekdays\(event\) \{.*?\n  \}/m, "guardRoutineWeekdays")
      expect(weekday_guard).to include("checkedDays.length === 0")
      expect(weekday_guard).to include("event.preventDefault()")
      expect(weekday_guard).to include("event.stopPropagation()")
      expect_ordered(weekday_guard, "event.preventDefault()", "event.stopPropagation()")
      expect(weekday_guard).to include("showRoutineWeekdayError(submitForm)")
      # Valid submits still fall through to the busy-form marking in the same handler.
      expect(submit_handler).to include("guardRoutineWeekdays(event)")
      expect(submit_handler).to include("data-busy-form")
      expect_ordered(submit_handler, "guardRoutineWeekdays(event)", "data-busy-form", "setBusyState(form, true)")
      busy_state = js_slice(busy_js, /function setBusyState\(form, active\) \{.*?\n  \}/m, "setBusyState")
      expect(busy_state).to include('setAttribute("data-busy-active", "true")')
      expect(busy_state).to include("data-original-label")
      expect(busy_js.scan('addEventListener("pageshow"').size).to eq(1)
    end

    it "uses trimmed plain responseText as the responseError banner message (#70)" do
      handler = js_slice(app_js, /htmx:responseError.*?showHtmxError\(message\);/m, "htmx:responseError handler")
      expect(handler).to include("responseText")
      expect(handler).to include("plainText && isPlainTextResponse(plainText)")
      expect(app_js).to include("function isPlainTextResponse(text)")
      expect(app_js).to include('(text || "").trim().charAt(0) !== "<"')
    end

    it "keeps beforeSwap to HTML partials excluding doctype and html documents (#235)" do
      before_swap = js_slice(app_js, /document\.addEventListener\("htmx:beforeSwap".*?\n  \}\);/m,
                             "htmx:beforeSwap handler")
      expect(before_swap).to include("isPlainTextResponse(response)")
      expect(before_swap).to include("partials-only")
      expect(before_swap).to include('indexOf("<!doctype")')
      expect(before_swap).to include('indexOf("<html")')
    end

    it "applies year mismatch in routine filtering and counts (#73)" do
      expect(filters_js).to include("data-year-groups")
      expect(routines_js).to include("data-default-years")
      expect(filters_js).to include("data-show-all-years")
      filter_body = js_slice(routines_js, /function applyRoutineStatusFilter.*?function parseTermSortKey/m,
                             "applyRoutineStatusFilter")
      expect(filter_body).to include("yearMismatch")
      expect(filter_body).to include("filters.cardMatchesYears")
      expect(filter_body).to include('filters.serverSelectedYears(document.querySelector("[data-default-years]"))')
      counts_body = js_slice(routines_js, /function syncRoutineCounts\(\) \{.*\n  \}/m, "syncRoutineCounts")
      expect(counts_body).to include("filters.cardMatchesYears")
      expect(counts_body).to include('filters.serverSelectedYears(document.querySelector("[data-default-years]"))')
      expect(routines_js).not_to include("routineCardMatchesYears")
      expect(routines_js).not_to include("routineDefaultYears")
      expect(routines_js).not_to include("getSelectedYears")
    end

    it "owns year-filter primitives in filters with a unified null guard and fresh reads (#86)" do
      expect(filters_js).to include("function serverSelectedYears(row)")
      expect(filters_js).to include("function cardMatchesYears(card, selectedYears)")
      expect(filters_js).to include("if (!selectedYears || selectedYears.length === 0) return true;")
      expect(filters_js).to include("serverSelectedYears: serverSelectedYears")
      expect(filters_js).to include("cardMatchesYears: cardMatchesYears")
      expect(routines_js).to include('filters.serverSelectedYears(document.querySelector("[data-default-years]"))')
      expect(routines_js).not_to include("getSelectedYears")
    end

    it "owns card-title extraction in filters and delegates from routines (#87)" do
      title_body = js_slice(filters_js, /function cardTitle\(card\) \{.*?\n  \}/m, "cardTitle")
      expect(title_body).to include(".notice-title")
      expect(title_body).to include(".skipped-title")
      expect(title_body).to include('((el || {}).textContent || "").trim().toLowerCase()')
      expect(filters_js).to include("cardTitle: cardTitle")
      expect(filters_js).to include("var titleA = cardTitle(a);")
      expect(filters_js).to include("var titleB = cardTitle(b);")
      expect(routines_js).to include("filters.cardTitle(a)")
      expect(routines_js).to include("filters.cardTitle(b)")
      expect(routines_js).not_to include("routineCardTitle")
    end

    it "owns the divider builder in filters preserving label, attr, and current divergences (#79)" do
      builder = js_slice(filters_js, /function buildDivider\(options\) \{.*?\n  \}/m, "buildDivider")
      expect(builder).to include("is-current-week")
      expect(builder).to include("options.attr")
      expect(builder).to include("options.value")
      expect(builder).to include("options.current")
      expect(builder).to include("options.label")
      expect(filters_js).to include("buildDivider: buildDivider")
      expect(filters_js).to include("removeElements: removeElements")
      expect(filters_js).to include('removeElements(list.querySelectorAll(".today-marker"))')
      expect(filters_js).to include('removeElements(list.querySelectorAll(".week-divider"))')
      expect(routines_js).to include('filters.removeElements(list.querySelectorAll("[data-term-divider]"))')
      week_dividers = js_slice(filters_js, /function syncWeekDividers\(list\) \{.*?\n  \}/m, "syncWeekDividers")
      expect(week_dividers).to include('"Date TBC"')
      expect(week_dividers).to include('"data-week-divider"')
      expect(week_dividers).to include("current: false")
      term_dividers = js_slice(routines_js, /function syncRoutineList\(list\) \{.*?\n  \}/m, "syncRoutineList")
      expect(term_dividers).to include('"No term set"')
      expect(term_dividers).to include('"data-term-divider"')
      expect(term_dividers).to include("filters.buildDivider")
      expect(term_dividers).to include('current: card.getAttribute("data-term-current") === "true"')
      today_marker = js_slice(filters_js, /function syncTodayMarker\(list, today\) \{.*?\n  \}/m, "syncTodayMarker")
      expect(today_marker).to include("is-current-week")
      expect(today_marker).not_to include("lastDated.nextSibling")
    end

    it "owns alert banner construction in filters for weekday and HTMX sites (#82)" do
      alert_body = js_slice(filters_js, /function createAlert\(message, attrName, attrValue\) \{.*?\n  \}/m,
                            "createAlert")
      expect(alert_body).to include("alert alert-danger")
      expect(alert_body).to include('setAttribute("role", "alert")')
      expect(alert_body).to include("setAttribute(attrName, attrValue)")
      expect(alert_body).to include("banner.textContent = message")
      expect(alert_body).not_to include("innerHTML")
      expect(filters_js).to include("createAlert: createAlert")
      expect(busy_js).to include('filters.createAlert("Select at least one weekday for the routine", ' \
                                 '"data-routine-weekday-error", "true")')
      expect(app_js).to include('filters.createAlert(message, "data-htmx-error", "true")')
      expect(app_js).to include('filters.removeElements(document.querySelectorAll("[data-htmx-error]"))')
    end

    it "drives status counts and pill groups from single owners (#80, #238)" do
      expect(filters_js).to include('var STATUS_FILTERS = ["upcoming", "pending", "approved", "skipped", "past"];')
      expect(filters_js).to include("var countKeys = STATUS_FILTERS;")
      expect(filters_js).not_to include("tabParam")
      expect(filters_js).to include('syncPillGroup("[data-status-filter]", "data-status-filter", statusFilter)')
      expect(filters_js).to include("syncPillGroup: syncPillGroup")
      expect(routines_js).to include('filters.syncPillGroup("[data-routine-status-filter]", ' \
                                     '"data-routine-status-filter", activeFilter)')
      expect_ordered(routines_js, "var ROUTINE_STATUS_KEYS", "function applyRoutineStatusFilter")
      expect(filters_js).not_to include("purgeStoredYears")
      expect(filters_js).not_to include("localStorage")
    end

    it "initializes routines on DOMContentLoaded and honors session-skipped in routines.js" do
      expect(app_js).to include("routines.initRoutines();")
      expect(routines_js).to include('var ROUTINE_STATUS_KEYS = ["active", "pending", "synced", "skipped"];')
      expect(routines_js).to include('getAttribute("data-session-skipped") === "true"')
    end

    it "wires the routines module into the app hub" do
      expect(app_js.scan("routines.applyRoutineStatusFilter").size).to eq(2)
      expect(app_js).to include("routines.syncRoutineCounts")
      expect(routines_js).to include("SchoolBellRoutines")
    end

    it "lowercases both titles in the client title sort (#125)" do
      expect(filters_js).to include("var titleA = cardTitle(a);")
      expect(filters_js).to include("var titleB = cardTitle(b);")
    end

    it "pins merge dialog selection bounds and submit state (#83)" do
      expect(merge_js).to include("var MIN_MERGE = 2;")
      expect(merge_js).to include("var MAX_MERGE = 10;")
      expect(merge_js).to include("cards.length < MIN_MERGE || cards.length > MAX_MERGE")
      open_dialog = js_slice(merge_js, /function openDialog\(\) \{.*?\n  \}/m, "openDialog")
      expect(open_dialog).to include("cards.length < MIN_MERGE")
      expect(open_dialog).not_to include("cards.length > MAX_MERGE")
      expect(open_dialog).to include("collectItems(cards)")
      expect(open_dialog).to include("buildTargetSection(items, approvedCount, defaultTargetIdx, hidden)")
      expect(open_dialog).to include("submitBtn.disabled = approvedCount > 1;")
      collected = js_slice(merge_js, /function collectItems\(cards\) \{.*?\n  \}/m, "collectItems")
      expect(collected).to include("return { items: items, approvedCount: approvedCount, " \
                                   "defaultTargetIdx: defaultTargetIdx };")
      target_section = js_slice(
        merge_js, /function buildTargetSection\(items, approvedCount, defaultTargetIdx, hidden\) \{.*?\n  \}/m,
        "buildTargetSection"
      )
      expect(target_section).to include("var hasApproved = approvedCount > 0;")
      expect(target_section).to include("target_fingerprint")
      expect(target_section).to include("source_fingerprints[]")
      expect(merge_js).not_to include("hasApproved = false")
      expect(merge_js).not_to include("hasApproved = true")
    end

    it "shows time, years, status, and source quote differentiators in merge options" do
      collected = js_slice(merge_js, /function collectItems\(cards\) \{.*?\n  \}/m, "collectItems")
      expect(collected).to include('card.getAttribute("data-start-time")')
      expect(collected).to include('card.getAttribute("data-end-date")')
      expect(collected).to include('card.getAttribute("data-year-groups")')
      expect(collected).to include('card.getAttribute("data-merge-source-quote")')
      expect(collected).to include('card.getAttribute("data-all-day")')
      expect(merge_js).to include("function formatDateLabel")
      expect(merge_js).to include("function formatDateRangeLabel")
      expect(merge_js).to include("function formatTimeLabel")
      expect(merge_js).to include("function todayIsoLabel")
      expect(merge_js).to include("function statusLabelFor")
      expect(merge_js).to include("function yearsLabelFor")
      expect(merge_js).to include("function quoteLabelFor")
      expect(merge_js).to include("function mergeDetailLines")
      expect(merge_js).to include('item.allDay === "true"')
      expect(merge_js).to include('"Time TBC"')
      target_section = js_slice(
        merge_js, /function buildTargetSection\(items, approvedCount, defaultTargetIdx, hidden\) \{.*?\n  \}/m,
        "buildTargetSection"
      )
      expect(target_section).to include("mergeDetailLines(item)")
    end

    it "dispatches clicks by selector branch in order (#234)" do
      click_handler = js_slice(app_js, /document\.addEventListener\("click", function \(event\) \{.*?\n  \}\);/m,
                               "click handler")
      expect_ordered(
        click_handler,
        "[data-sort-toggle]", "[data-hide-past-skipped]", "[data-edit-toggle]",
        "[data-routine-status-filter]", "[data-status-filter]", "[data-clear-all-filters]",
        "[data-merge-mode-toggle]", "[data-merge-cancel]", "[data-merge-open]",
        "[data-merge-dialog-close]"
      )
      expect(app_js).to include("var merge = window.SchoolBellMerge;")
      expect(app_js.scan("window.SchoolBellMerge").size).to eq(1)
      expect(app_js).to include("merge.setMode")
      expect(app_js).to include("merge.openDialog")
      expect(app_js).to include("merge.closeDialog")
      expect(app_js).to include("merge.updateBar")
    end
  end
end
