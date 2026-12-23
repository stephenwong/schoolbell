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

  it "filters events by status tab" do
    page.visit "/events"
    page.find("[data-status-filter=skipped]").click
    expect(page.has_text?("Swimming Carnival")).to be(true)
    expect(page.has_no_text?("P&C Meeting")).to be(true)
  end

  it "skips an event through HTMX and updates the counts" do
    page.visit "/events"
    page.find("#notice-#{"1" * 64}").click_button("Skip")
    expect(page.has_css?("[data-count=skipped]", exact_text: "2")).to be(true)
    expect(deps[:repo].get_notice("1" * 64)[:status]).to eq("skipped")
  end

  it "keeps a skipped event in place with Undo until the tab changes" do
    page.visit "/events"
    card = "#notice-#{"1" * 64}"
    page.find(card).click_button("Skip")
    page.find(card).click_button("Undo")
    expect(page.find(card).has_button?("Skip")).to be(true)

    page.find(card).click_button("Skip")
    expect(page.find(card).has_button?("Undo")).to be(true)
    page.find("[data-status-filter=pending]").click
    page.find("[data-status-filter=upcoming]").click
    expect(page.has_css?("#notice-#{"2" * 64}")).to be(true)
    expect(page.has_no_css?(card)).to be(true)
  end

  it "updates the counts after a delete, without ending a merge" do
    seed_notice("4" * 64, title: "Zoo Trip", start_date: (Date.today + 8).iso8601, status: "skipped")
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    page.find("[data-status-filter=skipped]").click
    page.all("[data-merge-select]", minimum: 2).each(&:check)

    page.accept_confirm { page.find("[aria-label='Delete Zoo Trip']").click }
    expect(page.has_css?("[data-count=skipped]", exact_text: "1")).to be(true)
    expect(page.has_css?("[data-merge-count]", exact_text: "1")).to be(true)
  end

  it "keeps a skipped routine in place with Undo" do
    seed_routine("a" * 64, title: "Library Day", year_groups: [])
    page.visit "/routines"
    page.find("#routine-#{"a" * 64}").click_button("Skip")
    expect(page.find("#routine-#{"a" * 64}").has_button?("Undo")).to be(true)
  end

  it "closes the Actions menu when the list is sorted" do
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.find("[data-sort-toggle]").click
    expect(page.has_no_css?("[data-toolbar-actions][open]")).to be(true)
  end

  it "shows every year group when a link opens another year's event" do
    deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
    seed_notice("4" * 64, title: "Year 6 Camp", start_date: (Date.today + 8).iso8601, year_groups: ["Year 6"])
    page.visit "/events?tab=pending#notice-#{"4" * 64}"
    expect(page.has_text?("Year 6 Camp")).to be(true)
    expect(page.has_text?("Showing all year groups")).to be(true)
  end

  it "opens the edit form on an event" do
    page.visit "/events"
    card = page.find("#notice-#{"1" * 64}")
    card.click_button("Edit")
    expect(card.has_field?("title", with: "P&C Meeting")).to be(true)
  end

  it "compares two selected events in the merge dialog" do
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    page.all("[data-merge-select]", minimum: 2).first(2).each(&:check)
    page.click_button("Compare & merge")
    expect(page.has_css?("dialog#merge-dialog[open]", text: "P&C Meeting")).to be(true)
  end

  it "expands a newsletter to its events" do
    page.visit "/demo/newsletters"
    pill = page.find("[data-newsletter-toggle]", match: :first)
    pill.click
    expect(pill["aria-expanded"]).to eq("true")
    expect(page.has_css?("##{pill["aria-controls"]}", visible: true)).to be(true)
  end

  it "blocks saving a routine with no weekday" do
    page.visit "/routines"
    page.find("summary, button", text: "Add Routine", match: :first).click
    page.fill_in("title", with: "Library Day", match: :first)
    page.click_button("Save Routine")
    expect(page.has_css?("[data-routine-weekday-error]", text: "Select at least one weekday")).to be(true)
  end
end
