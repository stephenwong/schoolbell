# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "The To-do tab in a real browser" do
  include_context "with a real browser"

  def day(offset) = (Date.today + offset).iso8601

  before do
    seed_notice("1" * 64, title: "Zoo Trip", start_date: day(9), action_required: "Return the permission note")
    seed_notice("2" * 64, title: "Athletics Day", start_date: day(30), deadline: day(2), action_required: true)
    seed_notice("3" * 64, title: "Medical Forms Due", start_date: day(-3), action_required: true)
    seed_notice("4" * 64, title: "Book Fair", start_date: day(4))
    sign_in
    viewport(:phone)
    page.visit "/events?tab=todo"
  end

  def titles = page.all(".notice-card .notice-title").map(&:text)

  def card(number) = "#notice-#{number.to_s * 64}"

  it "lists what is due soonest first, without weeks or a sort button" do
    expect(titles).to eq(["Medical Forms Due", "Athletics Day", "Zoo Trip"])
    expect(page).to have_css("[data-count=todo]", text: "3")
    expect(page).to have_no_css(".week-divider, .today-marker, [data-sort-toggle]")

    page.find("[data-status-filter=upcoming]").click
    expect(titles).to eq(["Athletics Day", "Zoo Trip", "Book Fair"])
    expect(page).to have_css(".week-divider", minimum: 1)
  end

  it "keeps a ticked card until the page is left, and Show done brings it back" do
    page.find(card(1)).click_button("Mark done")
    expect(page).to have_css("#{card(1)}[data-session-done]")
    expect(page).to have_css("[data-count=todo]", text: "2")

    page.find(card(1)).click_button("Not done")
    expect(page).to have_css("#{card(1)}[data-todo-state=open]")
    page.find(card(1)).click_button("Mark done")
    expect(page).to have_css("#{card(1)}[data-todo-state=done]")

    page.find("[data-status-filter=upcoming]").click
    page.find("[data-status-filter=todo]").click
    expect(page).to have_css(".notice-card", count: 2)
    page.click_button("Show done")
    expect(page).to have_css(".notice-card", count: 3)
  end

  it "still keeps the ticked card after it is edited and saved" do
    page.find(card(1)).click_button("Mark done")
    expect(page).to have_css("#{card(1)}[data-session-done]")
    page.find(card(1)).click_button("Edit")
    page.find(card(1)).fill_in("Location", with: "Zoo")
    page.find(card(1)).click_button("Save changes")

    expect(page).to have_css("#{card(1)} .meta-location", text: "Zoo")
    expect(page).to have_css("#{card(1)}[data-session-done]")
  end

  it "keeps a card skipped here, and searches within the tab" do
    page.find(card(1)).click_button("Skip")
    expect(page).to have_css("#{card(1)}.status-skipped")

    page.fill_in "Search events", with: "medical"
    expect(page).to have_css(".notice-card", count: 1)
    expect(page).to have_css("[data-count=todo]", text: "1")
  end

  it "fits the six pills in two rows on a phone" do
    tops = "Array.from(document.querySelectorAll('[data-status-filter]'), (el) => el.offsetTop)"
    expect(page.evaluate_script(tops).uniq.size).to eq(2)
    expect(layout_problems).to eq([])
  end

  it "shows the tab, with Show done, for a screenshot" do
    deps[:repo].keep_notice_reminder_link("2" * 64, event_id: "r1", date: day(2), text: "old")
    page.find(card(1)).click_button("Mark done")
    expect(page).to have_button("Show done")
    BrowserHarness::VIEWPORTS.each_key do |size|
      viewport(size)
      screenshot("todo-#{size}")
    end

    # A skipped card keeps Remove reminder when Google couldn't take it out.
    deps[:repo].update_notice_sync("2" * 64, status: "skipped")
    viewport(:phone)
    page.visit "/events?tab=skipped"
    expect(page).to have_button("Remove reminder")
    screenshot("skipped-reminder-phone")
  end
end
