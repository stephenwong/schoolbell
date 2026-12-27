# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

# BL-005: choosing events, then adding, skipping or merging them together.
RSpec.describe "Selecting several events" do
  include_context "with a real browser"

  let(:monday) { Date.today + ((1 - Date.today.wday) % 7) + 7 }
  let(:select_week) do
    week = SchoolBell::TermCalendar.week_group_for(monday.iso8601)
    "[aria-label='Select week, #{week[:label]}, #{week[:date_range]}']"
  end

  before do
    deps[:repo].finish_guide("sub-parent-1")
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 6" }, { name: "Leo", year_group: "Year 3" }])
    sign_in
    viewport(:desktop)
  end

  def seed(digit, title, day = 0, **)
    seed_notice(digit * 64, title: title, start_date: (monday + day).iso8601, **)
  end

  def seed_with_reminder(digit, title)
    seed(digit, title, 1, action_required: true)
    deps[:repo].keep_notice_reminder_link(digit * 64, event_id: "r1", date: Date.today.iso8601, text: "old")
  end

  def seed_one_of_each
    seed("1", "Year 3 Camp", 0, year_groups: ["Year 3"])
    seed("2", "Year 6 Camp", 1, year_groups: ["Year 6"])
    seed("3", "School Fete", 2)
    seed("4", "Senior Sport", 3, year_groups: ["Year 3", "Year 6"])
    seed("5", "Unclear Concert", 4, needs_review: true)
    seed("6", "Another Fete", 4, possible_duplicate_of: "3" * 64, possible_duplicate_title: "School Fete")
    seed("7", "Year 6 Disco", 7, year_groups: ["Year 6"])
    seed("8", "Old Assembly", -40)
    seed("9", "Book Fair", 1, status: "skipped")
    seed("a", "Zoo Trip", 1, status: "approved", sync_status: "synced")
  end

  def ticked
    page.all("[data-merge-select]:checked", visible: :all).map { |box| box["aria-label"].delete_prefix("Select ") }
  end

  def marked = page.all(".is-merge-selected", visible: :all).map { |card| card["data-merge-title"] }
  def bar = page.find("[data-merge-bar]")
  def bar_says?(text) = page.has_css?("[data-merge-bar] [role=status]", text: text)
  def choose_year(name) = page.find("[data-bulk-year]").select(name)
  def tab(name) = page.find("[data-status-filter=#{name}]").click
  def focused?(selector) = page.evaluate_script("document.activeElement.matches(#{selector.to_json})")
  def status_of(digit) = deps[:repo].get_notice(digit * 64)[:status]

  it "ticks what is showing and to review for the chosen year, and says what needs checking first" do
    seed_one_of_each
    page.visit "/events"
    expect(page.has_no_css?("[data-select-week]")).to be(true)
    start_merging
    expect(page.find("[data-bulk-year]").all("option").map(&:text)).to eq(["All years", "Year 3", "Year 6"])
    choose_year("Year 6")
    expect(ticked).to eq([])

    page.find(select_week).click
    expect(bar_says?("3 selected. 2 left out because they need checking.")).to be(true)
    expect(ticked).to contain_exactly("Year 6 Camp", "School Fete", "Senior Sport")
    page.click_button("Select all")
    page.find("[aria-label='Select Unclear Concert']").check
    expect(bar_says?("5 selected.")).to be(true)
    expect(page.has_no_text?("left out")).to be(true)
    page.click_button("Select all")
    expect(bar_says?("5 selected. 1 left out because it needs checking.")).to be(true)
    choose_year("Year 3")
    expect(page.has_no_text?("left out")).to be(true)
    page.click_button("Select all")
    expect(bar_says?("6 selected. 1 left out because it needs checking.")).to be(true)
    expect(marked).to match_array(ticked)
    expect(ticked).to contain_exactly("Year 3 Camp", "Year 6 Camp", "School Fete", "Senior Sport", "Year 6 Disco",
                                      "Unclear Concert")

    tab("past")
    expect(page.has_no_text?("left out")).to be(true)
    page.click_button("Select all")
    expect(bar_says?("6 selected. Nothing here to select.")).to be(true)
    expect(page.has_button?("Skip 0", disabled: true)).to be(true)
    page.find("[aria-label='Select Old Assembly']").check
    expect(page.has_button?("Add 1", disabled: false) && page.has_button?("Skip 0", disabled: true)).to be(true)
    expect(page.has_button?("Compare & merge", disabled: false)).to be(true)
    tab("upcoming")
    expect(page.has_button?("Add 6") && page.has_button?("Skip 6")).to be(true)

    page.click_button("Select all")
    expect(bar_says?("1 left out because it needs checking.")).to be(true)
    page.find("#notice-#{"6" * 64}").click_button("Skip")
    expect(page.has_no_text?("left out")).to be(true)
    page.find("[aria-label='Select Unclear Concert']").uncheck
    page.click_button("Select all")
    expect(bar_says?("1 left out because it needs checking.")).to be(true)
    page.fill_in("Search events", with: "camp")
    expect(page.has_no_text?("left out")).to be(true)
  end

  it "offers the years on the page when all are showing, and none when there is only one to choose" do
    seed("1", "Year 10 Expo", 0, year_groups: ["Year 10"], status: "skipped")
    seed("2", "Junior Camp", 1, year_groups: ["Year 2", "Kindergarten"])
    %w[3 4].each { |digit| seed(digit, "School Fete #{digit}", 2) }
    page.visit "/events?all=1"
    start_merging
    expect(page.find("[data-bulk-year]").all("option").map(&:text))
      .to eq(["All years", "Kindergarten", "Year 2", "Year 10"])
    choose_year("Year 2")
    tab("skipped")
    page.accept_confirm { page.find("#notice-#{"1" * 64}").click_button("Delete") }
    expect(page.has_no_css?("[data-bulk-year] option", text: "Year 10")).to be(true)
    expect(page.find("[data-bulk-year]").value).to eq("Year 2")

    tab("past")
    page.click_button("Select all")
    expect(bar_says?("Nothing here to select.")).to be(true)
    page.click_button("Show upcoming events")
    expect(page.has_no_text?("Nothing here to select.")).to be(true)

    deps[:repo].save_children([{ name: "Mia", year_group: "Year 6" }])
    page.visit "/events"
    start_merging
    expect(page.has_button?("Select all")).to be(true)
    expect(page.has_no_css?("[data-bulk-year]")).to be(true)

    seed_routine("a" * 64, title: "Library Day", year_groups: [])
    %w[/routines /demo].each do |path|
      page.visit path
      expect(page.has_css?(".week-divider")).to be(true)
      expect(page.has_no_css?("[data-select-week]", visible: :all)).to be(true), path
    end
  end

  it "counts what Add and Skip would each change, and adds up to 25 at a time", :aggregate_failures do
    seed("1", "Hat Day", 0, prep_idea: "Hat")
    seed_notice("2" * 64, title: "Undated Fair", start_date: nil)
    seed_with_reminder("3", "Permission Note")
    seed("4", "Unclear Concert", 1, needs_review: true)
    24.times { |index| seed_notice(format("%064x", index + 100), title: "Event #{index}", start_date: monday.iso8601) }
    page.visit "/events"
    start_merging
    expect(page.has_button?("Add 0", disabled: true) && page.has_button?("Skip 0", disabled: true)).to be(true)
    page.find("[aria-label='Select Permission Note']").check
    expect(page.has_button?("Add 1") && page.has_button?("Skip 0", disabled: true)).to be(true)
    expect(bar_says?("1 has a reminder, so it can't be skipped.")).to be(true)
    page.click_button("Select all")
    expect(page.has_button?("Add 26", disabled: true) && page.has_button?("Skip 26", disabled: false)).to be(true)
    expect(bar_says?("Add up to 25 at a time")).to be(true)
    expect(bar_says?("1 has an AI idea you haven't used")).to be(true)

    # With every hint showing. The last is a desktop zoomed to 400%.
    [[320, 568], [375, 800], [320, 256]].each do |width, height|
      page.current_window.resize_to(width, height)
      expect(layout_problems).to eq([])
      expect(bar_problems).to eq([]), "bar at #{width}x#{height}: #{bar_problems}"
      page.execute_script("document.querySelector('[data-merge-bar]').scrollIntoView()")
      screenshot("bar-#{width}x#{height}", full: false)
    end
    viewport(:desktop)

    page.find("[aria-label='Select Event 3']").uncheck
    expect(page.has_button?("Add 25", disabled: false)).to be(true)
    expect(page.has_no_text?("Add up to 25 at a time")).to be(true)
    page.find("[aria-label='Select Undated Fair']").uncheck
    expect(page.has_button?("Add 25") && page.has_button?("Skip 24")).to be(true)
  end

  it "asks before a skip only when another of the family's years sees one of the events" do
    seed_one_of_each
    question = lambda do |path, *titles|
      page.visit path
      start_merging(*titles)
      page.has_button?("Skip #{titles.size}")
      page.find("[data-bulk-skip]")["hx-confirm"]
    end
    one = "Skip 1 event? It is also for other year groups."
    asked = {
      "shared" => question.call("/events", "Senior Sport"),
      "whole school" => question.call("/events", "School Fete"),
      "one year" => question.call("/events", "Year 6 Camp"),
      "one of two" => question.call("/events", "Year 6 Camp", "School Fete"),
      "all years showing" => question.call("/events?all=1", "Year 6 Camp", "Year 3 Camp", "School Fete", "Senior Sport")
    }
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 6" }])
    asked["one saved year"] = question.call("/events?all=1", "Senior Sport", "School Fete")
    expect(asked).to eq(
      "shared" => one, "whole school" => one, "one year" => nil,
      "one of two" => "Skip 2 events? 1 of them is also for other year groups.",
      "all years showing" => "Skip 4 events? 2 of them are also for other year groups.",
      "one saved year" => nil
    )
  end

  it "skips the ticked events, and brings them back with Undo, by keyboard" do
    seed_one_of_each
    seed_with_reminder("b", "Permission Note")
    page.visit "/events"
    start_merging("Year 6 Camp", "Senior Sport", "Permission Note")
    page.find("#notice-#{"1" * 64}").click_button("Edit")
    page.find("#notice-#{"1" * 64}").fill_in("title", with: "Camp for Year 3")
    page.dismiss_confirm("You haven't saved your changes") { page.click_button("Skip 2") }
    page.find("#notice-#{"1" * 64}").click_button("Edit")
    page.dismiss_confirm("Skip 2 events? 1 of them is also for other year groups.") { page.click_button("Skip 2") }
    expect(%w[2 4].map { |digit| status_of(digit) }).to eq(%w[pending pending])

    page.accept_confirm { press_enter_on("[data-bulk-skip]") }
    expect(page.has_css?("[data-list-message]:focus [data-bulk-undo]")).to be(true)
    expect(page.find("[data-list-message]").text).to include("Skipped 2 events. Kept 1 event with a reminder.")
    expect(page.has_no_css?("[data-merge-bar], [data-select-week]")).to be(true)
    expect(%w[1 2 3 4 b].map { |digit| status_of(digit) }).to eq(%w[pending skipped pending skipped pending])
    look_at("undo")
    viewport(:desktop)

    page.driver.browser.keyboard.type(:Tab)
    expect(focused?("[data-bulk-undo]")).to be(true)
    page.driver.browser.keyboard.type(:Enter)
    expect(page.has_css?("[data-list-message]:focus", text: "Brought back 2 events.")).to be(true)
    expect(%w[2 4].map { |digit| status_of(digit) }).to eq(%w[pending pending])
  end

  it "keeps an event it said it can't skip, even once the other parent has removed the reminder" do
    seed_one_of_each
    seed_with_reminder("b", "Permission Note")
    page.visit "/events"
    start_merging("Year 6 Camp", "Permission Note")
    BrowserHarness::APP_LOCK.synchronize do
      saved = deps[:repo].get_notice("b" * 64)
      deps[:repo].clear_notice_reminder("b" * 64, event_id: "r1", updated_at: saved[:updated_at])
    end
    page.click_button("Skip 1")
    expect(page.has_css?("[data-list-message]", text: "Skipped 1 event. Left 1 event alone")).to be(true)
    expect(status_of("b")).to eq("pending")
  end

  it "waits for an event being saved before it can skip, and leaves that one out of Add" do
    seed_one_of_each
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_event) do
      wait_without_the_lock { { sync_status: "synced", cal_event_id: "cal-1" } }
    end
    page.visit "/events"
    start_merging("Year 6 Camp", "School Fete")
    page.find("#notice-#{"2" * 64}").click_button("Add to Calendar")
    expect(page.has_button?("Add 1", disabled: false) && page.has_button?("Skip 2", disabled: true)).to be(true)
    page.find("[aria-label='Select School Fete']").uncheck
    expect(page.has_button?("Skip 1", disabled: true)).to be(true)

    held_replies << true
    expect(page.has_css?("#notice-#{"2" * 64}", text: "In Calendar")).to be(true)
    expect(page.has_button?("Add 0", disabled: true) && page.has_button?("Skip 0", disabled: true)).to be(true)
  end

  it "goes from the menu to the bar and the weeks by keyboard, and back on Cancel" do
    seed_one_of_each
    page.visit "/events"
    press_enter_on_menu_item
    expect(focused?("[data-merge-bar]")).to be(true)
    ["[data-merge-cancel]", "[data-bulk-year]", "[data-select-all]", "[data-select-week]"].each do |control|
      page.driver.browser.keyboard.type(:Tab)
      expect(focused?(control)).to be(true), control
    end
    # The key goes on repeating once the focus has moved to the menu.
    hold_enter_on("[data-merge-cancel]")
    expect(focused?("[data-toolbar-actions] > summary")).to be(true)
    expect(page.has_no_css?("[data-toolbar-actions][open]")).to be(true)
    2.times { press_enter_on_menu_item }
    expect(page.has_no_css?("[data-merge-bar]")).to be(true)
    expect(focused?("[data-toolbar-actions] > summary")).to be(true)

    # A tap on Cancel leaves the page where it was.
    start_merging
    page.execute_script("window.scrollTo(0, 400)")
    bar.click_button("Cancel")
    expect(page.has_no_css?("[data-merge-bar]")).to be(true)
    expect(page.evaluate_script("window.scrollY")).to eq(400)
  end

  it "keeps the keyboard's place on Select week, and is accessible on a phone and a desktop", :aggregate_failures do
    seed_one_of_each
    page.visit "/events"
    start_merging
    tab_to("[data-select-week]")
    page.driver.browser.keyboard.type(:Enter)
    page.execute_script("document.querySelector('#notice-#{"1" * 64} [hx-post$=\"/skip\"]').click()")
    expect(page.has_css?("#notice-#{"1" * 64}.status-skipped")).to be(true)
    expect(focused?("[data-select-week]")).to be(true)

    page.find(select_week).click
    look_at("selecting") { |size| expect(bar_problems).to eq([]), "bar at #{size} width" }
  end

  def look_at(state)
    %i[phone tablet desktop].each do |size|
      viewport(size)
      screenshot("events-#{size}-#{state}")
      expect(layout_problems).to eq([])
      yield size if block_given?
      expect(axe_violations).to eq([]) unless size == :tablet
    end
  end

  def press_enter_on_menu_item
    page.find("summary", text: "Actions").click
    press_enter_on("[data-merge-mode-toggle]")
  end

  def press_enter_on(selector)
    page.execute_script("document.querySelector(#{selector.to_json}).focus()")
    page.driver.browser.keyboard.type(:Enter)
  end

  # Anything cut off or overlapping in the bar, and the end of the page hidden behind it.
  def bar_problems
    page.execute_script("window.scrollTo(0, document.body.scrollHeight)")
    page.evaluate_script(<<~JS)
      (() => {
        const bar = document.querySelector("[data-merge-bar]"), box = bar.getBoundingClientRect(), problems = [];
        const parts = Array.from(bar.querySelectorAll("button, select, p")).filter((el) => el.getClientRects().length);
        parts.forEach((el, index) => {
          const a = el.getBoundingClientRect();
          if (a.left < box.left || a.right > box.right || a.bottom > box.bottom) problems.push("outside: " + el.textContent);
          if (el.scrollWidth > el.clientWidth + 1) problems.push("cut off: " + el.textContent);
          parts.slice(index + 1).forEach((other) => {
            const b = other.getBoundingClientRect();
            if (a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom && a.height && b.height) {
              problems.push("overlap: " + el.textContent + " / " + other.textContent);
            }
          });
        });
        const last = Array.from(document.querySelectorAll(".notice-card:not([hidden])")).pop().getBoundingClientRect();
        if (last.bottom > box.top && last.top < box.bottom) problems.push("covers the last event");
        return problems;
      })()
    JS
  end
end
