# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Interactions in a real browser" do
  include_context "with a real browser"

  before do
    seed_notice("1" * 64, title: "P&C Meeting", start_date: (Date.today + 5).iso8601)
    seed_notice("2" * 64, title: "Book Fair", start_date: (Date.today + 6).iso8601)
    seed_notice("3" * 64, title: "Swimming Carnival", start_date: (Date.today + 7).iso8601, status: "skipped")
    sign_in
    viewport(:phone)
  end

  def delete_events(*fingerprints)
    deps[:repo].bulk_update_notice_sync(fingerprints, status: "skipped")
    fingerprints.each { |fingerprint| deps[:repo].delete_notice(fingerprint) }
  end

  def dividers(attribute) = page.all("[#{attribute}] .week-divider-label").map { |label| label.text(:all).downcase }

  def card_titles = page.all(".notice-card .notice-title, .notice-card .skipped-title").map(&:text)

  def expect_opened(tab, selector)
    expect(page.has_css?("[data-status-filter=#{tab}][aria-pressed=true], " \
                         "[data-routine-status-filter=#{tab}][aria-pressed=true]")).to be(true), "#{tab} tab"
    expect(page.has_css?("#{selector}.is-target-highlight")).to be(true), "#{selector} highlighted"
  end

  it "opens the tab holding the event that a link points to, whatever tab the link names" do
    seed_notice("5" * 64, title: "Athletics Day", start_date: (Date.today - 20).iso8601)

    page.visit "/events?tab=pending#notice-#{"3" * 64}"
    expect_opened("skipped", "#notice-#{"3" * 64}")
    page.visit "/events?tab=upcoming#notice-#{"5" * 64}"
    expect_opened("past", "#notice-#{"5" * 64}")
  end

  it "opens the tab and year group holding the routine that a link points to" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    seed_routine("a" * 64, title: "Library Day", year_groups: [], status: "skipped")
    seed_routine("b" * 64, title: "Year 6 Band", year_groups: ["Year 6"])

    page.visit "/routines?tab=active#routine-#{"a" * 64}"
    expect_opened("skipped", "#routine-#{"a" * 64}")
    page.visit "/routines?tab=synced#routine-#{"b" * 64}"
    expect_opened("pending", "#routine-#{"b" * 64}")
    expect(page.has_text?("Showing all year groups")).to be(true)
  end

  it "shows every year group, on the default tab, when clearing the routine filters finds nothing" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    seed_routine("a" * 64, title: "Library Day", year_groups: [], status: "skipped")
    page.visit "/routines?tab=pending"
    page.click_button("Show upcoming routines")
    expect(page).to have_current_path("/routines?all=1")
  end

  it "opens a linked newsletter, which its header closes and its list of items does not" do
    sha = "c" * 64
    deps[:repo].save_newsletter(sha, status: "ok", source_url: "https://school.example.edu.au/enews?nid=1",
                                     newsletter_heading: "Newsletter 8th February, Term 1 Week 2")
    seed_notice("4" * 64, title: "Zoo Trip", start_date: (Date.today + 8).iso8601, newsletter_sha256: sha)
    page.visit "/newsletters#nl-#{sha}"
    card = "#nl-#{sha}"
    expect(page.has_css?("#{card}.is-target-highlight.is-open")).to be(true)
    expect(page.evaluate_script("getComputedStyle(document.querySelector('#{card}')).outlineStyle")).to eq("solid")

    page.find("#{card} .nl-sub-heading").click
    expect(page.has_css?("#{card} .nl-tray", visible: true)).to be(true)
    page.find("#{card} .nl-title").click
    expect(page.has_css?("#{card} .nl-tray", visible: :hidden)).to be(true)
  end

  it "shows only the newest error, and none once a button or a delete works" do
    allow(deps[:repo]).to receive(:get_notice).and_call_original
    %w[1 2].each { |digit| allow(deps[:repo]).to receive(:get_notice).with(digit * 64).and_return(nil) }
    first, second = %w[1 2].map { |digit| "#notice-#{digit * 64}" }
    page.visit "/events"
    page.find(first).click_button("Skip")
    expect(page.has_css?("#{first} [data-htmx-error]")).to be(true)
    page.find(second).click_button("Skip")
    expect(page.has_css?("#{second} [data-htmx-error]")).to be(true)
    expect(page.has_css?("[data-htmx-error]", count: 1)).to be(true)

    allow(deps[:repo]).to receive(:get_notice).with("2" * 64).and_call_original
    page.find(first).click_button("Skip")
    expect(page.has_css?("#{first} [data-htmx-error]")).to be(true)
    page.find(second).click_button("Skip")
    expect(page.has_css?("#{second}.status-skipped")).to be(true)
    expect(page.has_no_css?("[data-htmx-error]", visible: :all)).to be(true)

    page.find(first).click_button("Skip")
    expect(page.has_css?("[data-htmx-error]")).to be(true)
    page.find("[data-status-filter=skipped]").click
    page.accept_confirm { page.find("[aria-label='Delete Swimming Carnival']").click }
    expect(page.has_no_css?("[data-htmx-error]", visible: :all)).to be(true)
  end

  ["<!DOCTYPE html><html>", "<html>"].each do |start|
    it "keeps the card, and says what happened, when an error comes back as a whole web page starting #{start}" do
      app = BrowserHarness.current_app
      BrowserHarness.current_app = lambda do |env|
        next app.call(env) unless env["PATH_INFO"].end_with?("/skip")

        [503, { "content-type" => "text/html" }, ["#{start}<body>Service down</body></html>"]]
      end
      card = "#notice-#{"1" * 64}"
      page.visit "/events"
      page.find(card).click_button("Skip")
      expect(page.has_css?("#{card} [data-htmx-error]", text: "Action failed (HTTP 503)")).to be(true)
      expect(page.find(card).has_button?("Skip")).to be(true)
    end
  end

  it "says inside the merge dialog why a merge was refused" do
    page.visit "/events"
    start_merging
    page.all("[data-merge-select]", minimum: 2).each(&:check)
    page.click_button("Compare & merge")
    delete_events("2" * 64)
    page.find("#merge-dialog button[type=submit]").click
    expect(page.has_css?("#merge-dialog[open] [data-merge-dialog-body] [data-htmx-error]")).to be(true)
  end

  it "offers only an added event to keep, ticked, and blocks merging two added ones" do
    %w[4 5].each do |digit|
      seed_notice(digit * 64, title: "Added #{digit}", start_date: (Date.today + 9).iso8601, status: "approved")
    end
    page.visit "/events"
    start_merging("P&C Meeting", "Added 4")
    page.click_button("Compare & merge")
    keep = page.find("#merge-dialog fieldset", text: "Event to keep")
    expect(keep.all("input").map { |input| [input.value, input.checked?] }).to eq([["4" * 64, true]])
    expect(page.has_css?("#merge-dialog button[type=submit]:not([disabled])")).to be(true)

    page.find("#merge-dialog").click_button("Cancel")
    page.find("[aria-label='Select Added 5']").check
    page.click_button("Compare & merge")
    expect(page.has_css?("#merge-dialog .alert-warn", text: "Select only one added event")).to be(true)
    expect(page.has_css?("#merge-dialog button[type=submit][disabled]")).to be(true)
  end

  it "keeps one heading for each week, and marks today only when the list crosses it" do
    seed_notice("4" * 64, title: "Art Show", start_date: nil)
    page.visit "/events"
    expect(dividers("data-week-divider")).to include("date tbc")
    expect(page.has_no_css?(".today-marker")).to be(true)

    seed_notice("5" * 64, title: "Assembly", start_date: Date.today.iso8601)
    page.visit "/events"
    once = lambda do
      weeks = page.all(".notice-card", minimum: 1).map { |card| card["data-week-key"] || "tbd" }.uniq
      expect(page.all(".week-divider").map { |heading| heading["data-week-divider"] }).to eq(weeks)
      expect(page.has_css?(".today-marker", count: 1)).to be(true)
      expect(page.has_css?(".week-divider.is-current-week", count: 1)).to be(true)
    end
    once.call
    page.find("[data-status-filter=skipped]").click
    page.find("[data-status-filter=upcoming]").click
    once.call
  end

  it "keeps one heading for each term, marks the current one, and sorts by name within it" do
    current = { effective_label: "This term", start_date: (Date.today - 7).iso8601,
                end_date: (Date.today + 30).iso8601, year_groups: [] }
    seed_routine("a" * 64, title: "Art", **current)
    seed_routine("b" * 64, title: "Band", **current)
    seed_routine("c" * 64, title: "Chess", year_groups: [], effective_label: nil, start_date: nil, end_date: nil)
    # No term is current in the school holidays, so say that each dated one is.
    allow(SchoolBell::TermCalendar).to receive(:term_group_for).and_wrap_original do |original, *args, **options|
      original.call(*args, **options).then { |group| group.merge(current: group[:key] != "no-term") }
    end
    page.visit "/routines"
    headings = dividers("data-term-divider")
    expect(headings.size).to eq(2)
    expect(headings).to include("no term set")
    expect(page.has_css?(".week-divider.is-current-week", count: 1)).to be(true)
    page.find("[data-routine-status-filter=pending]").click
    page.find("[data-routine-status-filter=active]").click
    expect(dividers("data-term-divider")).to eq(headings)

    expect(card_titles).to eq(%w[Art Band Chess])
    card = page.find("#routine-#{"a" * 64}")
    card.click_button("Edit")
    card.fill_in("Routine name", with: "Zumba")
    card.click_button("Save changes")
    expect(page.has_css?("#routine-#{"a" * 64} .notice-title", text: "Zumba")).to be(true)
    expect(card_titles).to eq(%w[Band Zumba Chess])
  end

  it "takes a routine moved to another year group off the list and the counts" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    seed_routine("a" * 64, title: "Library Day", year_groups: ["Year 3"])
    page.visit "/routines"
    card = page.find("#routine-#{"a" * 64}")
    card.click_button("Edit")
    card.fill_in("Year groups", with: "Year 6")
    card.click_button("Save changes")
    expect(page.has_css?("[data-routine-count=active]", exact_text: "0")).to be(true)
    expect(page.has_no_css?("#routine-#{"a" * 64}")).to be(true)
  end

  it "keeps the evening time and its No evening reminder box in step, and sends no time before noon",
     :aggregate_failures do
    seed_routine("a" * 64, title: "Library Day", year_groups: [], evening_time: "20:15")
    page.visit "/routines"
    card = page.find("#routine-#{"a" * 64}")
    card.click_button("Edit")
    time = -> { card.find_field("Evening reminder").value }
    tick_and_untick = lambda do
      card.check("No evening reminder")
      ticked = time.call
      card.uncheck("No evening reminder")
      [ticked, time.call]
    end
    expect(tick_and_untick.call).to eq(["", "20:15"])
    card.fill_in("Evening reminder", with: "21:00")
    expect(tick_and_untick.call).to eq(["", "21:00"])
    card.check("No evening reminder")
    card.fill_in("Evening reminder", with: "09:00")
    expect(card.has_unchecked_field?("No evening reminder")).to be(true)
    card.click_button("Save changes")
    expect(page.has_css?("#routine-#{"a" * 64} input[name=evening_time]:focus:invalid")).to be(true)
    page.driver.browser.network.wait_idle
    expect(page.driver.browser.network.traffic.map(&:url).grep(%r{/edit\z})).to eq([])

    card.check("No evening reminder")
    card.click_button("Save changes")
    expect(page.has_no_css?("#routine-edit-#{"a" * 64}")).to be(true)
    expect(deps[:repo].get_routine("a" * 64)[:evening_time]).to eq("none")
    page.find("#routine-#{"a" * 64}").click_button("Edit")
    expect(page.has_checked_field?("No evening reminder")).to be(true)
    page.find("#routine-#{"a" * 64}").uncheck("No evening reminder")
    expect(page.find("#routine-#{"a" * 64}").find_field("Evening reminder").value).to eq("19:30")
  end

  it "sends nothing when a routine's edit form is saved with no day ticked" do
    seed_routine("a" * 64, title: "Library Day", year_groups: [])
    page.visit "/routines"
    card = page.find("#routine-#{"a" * 64}")
    card.click_button("Edit")
    card.uncheck("Tue")
    card.click_button("Save changes")
    expect(page.has_css?("[data-routine-weekday-error]")).to be(true)
    page.driver.browser.network.wait_idle
    expect(page.driver.browser.network.traffic.map(&:url).grep(%r{/edit\z})).to eq([])
  end

  it "keeps a skipped event in place with Undo until the tab changes" do
    page.visit "/events"
    card = "#notice-#{"1" * 64}"
    page.find(card).click_button("Skip")
    page.find(card).click_button("Undo")
    expect(page.find(card).has_button?("Skip")).to be(true)

    page.find(card).click_button("Skip")
    expect(page.find(card).has_button?("Undo")).to be(true)
    expect(page.has_css?("[data-count=skipped]", exact_text: "2")).to be(true)
    expect(deps[:repo].get_notice("1" * 64)[:status]).to eq("skipped")
    page.find("[data-status-filter=skipped]").click
    expect(page.has_text?("Swimming Carnival") && page.has_text?("P&C Meeting")).to be(true)
    expect(page.has_no_text?("Book Fair")).to be(true)
    page.find("[data-status-filter=pending]").click
    page.find("[data-status-filter=upcoming]").click
    expect(page.has_css?("#notice-#{"2" * 64}")).to be(true)
    expect(page.has_no_css?(card)).to be(true)
  end

  it "updates the counts after a delete, without ending a merge" do
    seed_notice("4" * 64, title: "Zoo Trip", start_date: (Date.today + 8).iso8601, status: "skipped")
    page.visit "/events"
    start_merging
    page.find("[data-status-filter=skipped]").click
    page.all("[data-merge-select]", minimum: 2).each(&:check)

    page.accept_confirm { page.find("[aria-label='Delete Zoo Trip']").click }
    expect(page.has_css?("[data-count=skipped]", exact_text: "1")).to be(true)
    expect(page.has_css?("[data-merge-count]", exact_text: "1")).to be(true)
  end

  it "says so when the last event or routine has been deleted" do
    deps[:repo].finish_guide("sub-parent-1")
    delete_events("1" * 64, "2" * 64)
    page.visit "/events?tab=skipped"
    page.accept_confirm { page.find("[aria-label='Delete Swimming Carnival']").click }
    expect(page.has_text?("No events to review yet.")).to be(true)

    seed_routine("a" * 64, title: "Library Day", year_groups: [])
    page.visit "/routines"
    page.find("#routine-#{"a" * 64}").click_button("Edit")
    page.accept_confirm { page.find("#routine-#{"a" * 64}").click_button("Delete") }
    expect(page.has_text?("No routines yet.")).to be(true)
  end

  it "keeps a skipped event out of Upcoming when Clear skipped has to leave it" do
    seed_notice("3" * 64, title: "Swimming Carnival", start_date: (Date.today + 7).iso8601,
                          status: "skipped", sync_status: "synced", cal_event_id: "cal-3")
    seed_notice("4" * 64, title: "Zoo Trip", start_date: (Date.today + 8).iso8601, status: "skipped")
    delete_events("1" * 64, "2" * 64)
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.accept_confirm { page.click_button("Clear skipped") }

    expect(page.has_text?("Cleared 1 skipped event")).to be(true)
    expect(page.has_css?("[data-count=upcoming]", exact_text: "0")).to be(true)
    expect(page.has_no_css?(".notice-card")).to be(true)
    page.find("[data-status-filter=skipped]").click
    expect(page.has_css?(".notice-card", text: "Swimming Carnival")).to be(true)
  end

  it "keeps a half-typed new routine when the last routine is deleted" do
    deps[:repo].finish_guide("sub-parent-1")
    seed_routine("a" * 64, title: "Library Day", year_groups: [])
    page.visit "/routines"
    page.click_button("+ Add Routine")
    page.find("#add-routine-drawer").fill_in("title", with: "Band practice")
    page.find("#routine-#{"a" * 64}").click_button("Edit")
    page.accept_confirm { page.find("#routine-#{"a" * 64}").click_button("Delete") }
    expect(page.has_no_css?(".notice-card")).to be(true)
    expect(page.find("#add-routine-drawer").has_field?("title", with: "Band practice")).to be(true)
  end

  it "sorts the list by date, then name, and closes the Actions menu" do
    seed_notice("4" * 64, title: "Art Show", start_date: (Date.today + 6).iso8601)
    page.visit "/events"
    expect(card_titles.first(3)).to eq(["Art Show", "Book Fair", "P&C Meeting"])
    page.find("summary", text: "Actions").click
    page.find("[data-sort-toggle]").click
    expect(page.has_no_css?("[data-toolbar-actions][open]")).to be(true)
    expect(card_titles.first(3)).to eq(["P&C Meeting", "Art Show", "Book Fair"])

    card = page.find("#notice-#{"4" * 64}")
    card.click_button("Edit")
    card.fill_in("title", with: "Zoo Show")
    card.click_button("Save changes")
    expect(page.has_css?(".notice-title", text: "Zoo Show")).to be(true)
    expect(card_titles.first(3)).to eq(["P&C Meeting", "Book Fair", "Zoo Show"])
  end

  it "shows every year group when a link opens another year's event" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    seed_notice("4" * 64, title: "Year 6 Camp", start_date: (Date.today + 8).iso8601, year_groups: ["Year 6"])
    page.visit "/events?tab=pending#notice-#{"4" * 64}"
    expect(page.has_text?("Year 6 Camp")).to be(true)
    expect(page.has_text?("Showing all year groups")).to be(true)
  end

  it "does not save a two-digit year or a name made only of spaces" do
    fingerprint = "1" * 64
    before = deps[:repo].get_notice(fingerprint)
    page.visit "/events"
    page.find("#notice-#{fingerprint}").click_button("Edit")

    page.execute_script("document.getElementById('notice-#{fingerprint}-start_date').value = '0027-03-11'")
    page.find("#notice-#{fingerprint}").click_button("Save changes")
    expect(page.evaluate_script("document.activeElement.name")).to eq("start_date")

    page.execute_script("document.getElementById('notice-#{fingerprint}-start_date').value = '2027-03-11'")
    page.find("#notice-#{fingerprint}-title").set("   ")
    page.find("#notice-#{fingerprint}").click_button("Save changes")
    expect(page.evaluate_script("document.activeElement.name")).to eq("title")

    expect(deps[:repo].get_notice(fingerprint)).to eq(before)
  end

  it "keeps a tick for merging when the ticked event is edited" do
    page.visit "/events"
    start_merging("P&C Meeting", "Book Fair")

    card = page.find("#notice-#{"2" * 64}")
    card.click_button("Edit")
    card.fill_in("title", with: "Book Fair stall")
    card.click_button("Save changes")

    expect(page.has_css?(".notice-card.is-merge-selected", text: "Book Fair stall")).to be(true)
    expect(page.has_css?("[data-merge-count]", exact_text: "2")).to be(true)
    expect(page.find("[aria-label='Select Book Fair stall']")).to be_checked

    page.find("[data-merge-cancel]").click
    expect(page.has_no_css?("[data-merge-bar], .is-merge-selected")).to be(true)
  end

  it "signs out or disconnects once when the button is double-clicked" do
    # The first click has already ended the session while its reply is on the way.
    allow(deps[:repo].session_revocations).to receive(:bump!).and_wrap_original do |original, *args|
      original.call(*args).tap { sleep 0.3 }
    end
    allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present).and_return(nil)

    ["Sign Out", "Disconnect Google Calendar"].each do |label|
      sign_in(in_browser: true)
      page.visit "/settings"
      page.execute_script(<<~JS, page.find_button(label))
        arguments[0].click();
        setTimeout(function (button) { button.click(); }, 100, arguments[0]);
      JS
      # A second request would replace the first reply with an error, so this never arrives.
      expect(page.has_current_path?("/demo")).to be(true), "after #{label}"
    end
  end

  it "shows the same time in the merge window as on the card, for shown and skipped events" do
    timed = { start_date: (Date.today + 7).iso8601, all_day: false }
    seed_notice("1" * 64, **timed, title: "Early finish", end_time: "14:30")
    seed_notice("2" * 64, **timed, title: "Early finish day", start_time: "09:00", end_time: "14:30")
    seed_notice("3" * 64, title: "Early finish for all", start_date: (Date.today + 7).iso8601, status: "skipped")
    seed_notice("4" * 64, title: "Hats", start_date: (Date.today + 7).iso8601, year_groups: ["Year 2"],
                          source_quote: "Bring a hat")
    page.visit "/events"
    start_merging
    page.all("[data-merge-select]").each(&:check)
    page.find("[data-status-filter=skipped]").click
    page.find("[data-merge-select]").check
    page.click_button("Compare & merge")

    expect(page.find("#merge-dialog").text).to include("Until 2:30 PM", "9:00 AM – 2:30 PM", "All day", "Year 2",
                                                       "All years", "To review", "Skipped", "Bring a hat")
    expect(page.find("#merge-dialog")).to have_no_text("Time TBC")
  end

  describe "choosing what to keep in the merge dialog" do
    let(:one_day) { Date.today + 10 }
    let(:first_day) { Date.today + 20 }
    let(:last_day) { Date.today + 24 }

    before do
      seed_notice("5" * 64, title: "Book Day", start_date: one_day.iso8601, location: "Library")
      seed_notice("6" * 64, title: "Book Week", start_date: first_day.iso8601, end_date: last_day.iso8601,
                            location: "Hall")
    end

    def compare(*digits)
      page.visit "/events"
      start_merging
      digits.each { |digit| page.find("#notice-#{digit * 64} [data-merge-select]").check }
      page.click_button("Compare & merge")
    end

    def pick(legend, text)
      page.find("#merge-dialog fieldset", text: legend).find("label", text: text, match: :first).click
    end

    def ticked_date = page.find("#merge-dialog fieldset", text: "Date").find("label:has(:checked)").text

    def merge_and_read(fingerprint, merged: "1 event")
      page.find("#merge-dialog button[type=submit]").click
      expect(page.has_css?("[role=status]", text: "Merged #{merged}")).to be(true)
      deps[:repo].get_notice(fingerprint)
    end

    it "uses the details of the event being kept, except one picked by hand" do
      compare("5", "6")
      pick("Event to keep", "Book Day")
      pick("Location", "Hall")
      pick("Event to keep", "Book Week")
      pick("Event to keep", "Book Day")

      expect(merge_and_read("5" * 64)).to include(
        title: "Book Day", start_date: one_day.iso8601, end_date: nil, location: "Hall"
      )
    end

    it "takes both dates of the other event" do
      compare("5", "6")
      pick("Event to keep", "Book Day")
      pick("Date", first_day.strftime("%a %-d %b"))
      expect(merge_and_read("5" * 64)).to include(start_date: first_day.iso8601, end_date: last_day.iso8601)
    end

    it "drops the end date when a one-day date is picked instead" do
      compare("5", "6")
      pick("Event to keep", "Book Week")
      pick("Date", one_day.strftime("%a %-d %b"))
      expect(merge_and_read("6" * 64)).to include(start_date: one_day.iso8601, end_date: nil)
    end

    it "saves the date that was ticked when a one-day event ends the day it starts" do
      seed_notice("7" * 64, title: "Book Day again", start_date: first_day.iso8601, end_date: first_day.iso8601)
      compare("5", "6", "7")
      pick("Event to keep", "Book Day again")

      expect(ticked_date).to include(last_day.strftime("%a %-d %b"))
      expect(merge_and_read("7" * 64, merged: "2 events")).to include(
        start_date: first_day.iso8601, end_date: last_day.iso8601
      )
    end

    it "only takes a longer event's last day by choice after a parent removed it" do
      seed_notice("7" * 64, title: "Book Day again", start_date: first_day.iso8601, edited_fields: ["end_date"])
      compare("5", "6", "7")
      pick("Event to keep", "Book Day again")
      expect(ticked_date).to eq(first_day.strftime("%a %-d %b"))

      pick("Date", last_day.strftime("%a %-d %b"))
      expect(merge_and_read("7" * 64, merged: "2 events")).to include(
        start_date: first_day.iso8601, end_date: last_day.iso8601
      )
    end
  end

  it "expands a newsletter to its events" do
    page.visit "/demo/newsletters"
    pill = page.find("[data-newsletter-toggle]", match: :first)
    pill.click
    expect(pill["aria-expanded"]).to eq("true")
    expect(page.has_css?("##{pill["aria-controls"]}", visible: true)).to be(true)
  end
end
