# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Using a page after the other parent has changed something" do
  include_context "with a real browser"

  let(:repo) { deps[:repo] }
  let(:day) { (Date.today + 5).iso8601 }
  let(:later) { (Date.today + 12).iso8601 }

  before do
    seed_notice("1" * 64, title: "Parent Interviews", start_date: day, start_time: "09:00")
    seed_notice("2" * 64, title: "Book Fair", start_date: day)
    seed_notice("3" * 64, title: "Zoo Trip", start_date: day, status: "skipped")
    sign_in
    viewport(:desktop)
  end

  it "saves only the event details changed here" do
    page.visit "/events"
    repo.update_notice_fields("1" * 64, start_time: "13:15", location: "Library")

    card = page.find("#notice-#{"1" * 64}")
    card.click_button("Edit")
    card.fill_in("Due date", with: Date.iso8601(day))
    card.check("Action needed")
    card.click_button("Save changes")

    expect(page.has_css?("#notice-#{"1" * 64}", text: "Library")).to be(true)
    expect(repo.get_notice("1" * 64))
      .to include(deadline: day, action_required: true, start_time: "13:15", location: "Library")
  end

  it "saves only the routine details changed here" do
    seed_routine("a" * 64, title: "Library Day", days_of_week: ["TU"], year_groups: [])
    page.visit "/routines"
    repo.update_routine_fields("a" * 64, { days_of_week: ["WE"] })

    card = page.find("#routine-#{"a" * 64}")
    card.click_button("Edit")
    card.fill_in("Routine name", with: "Library borrowing")
    card.click_button("Save changes")

    expect(page.has_css?("#routine-#{"a" * 64}", text: "Every Wed")).to be(true)
    expect(repo.get_routine("a" * 64)).to include(title: "Library borrowing", days_of_week: ["WE"])
  end

  it "skips and clears only the events shown here" do
    page.visit "/events"
    seed_notice("4" * 64, title: "Swimming Carnival", start_date: day)
    seed_notice("5" * 64, title: "Fun Run", start_date: day, status: "skipped")

    page.find("summary", text: "Actions").click
    page.accept_confirm { page.click_button("Clear skipped") }
    expect(page.has_text?("Cleared 1 skipped event.")).to be(true)
    expect(repo.get_notice("3" * 64)).to be_nil
    expect(repo.get_notice("5" * 64)).to include(status: "skipped")

    repo.update_notice_sync("4" * 64, status: "pending")
    seed_notice("6" * 64, title: "Art Show", start_date: day)
    page.find("summary", text: "Actions").click
    page.click_button("Skip remaining")
    expect(page.has_css?("[data-count=pending]", exact_text: "1")).to be(true)
    expect(%w[1 2 4 6].map { |digit| repo.get_notice(digit * 64)[:status] }).to eq(%w[skipped skipped skipped pending])
  end

  it "merges without moving the kept event back to its old date" do
    seed_notice("4" * 64, title: "Parent Teacher Interviews", start_date: (Date.today + 6).iso8601, location: "Hall")
    page.visit "/events"
    repo.update_notice_fields("1" * 64, start_date: later, title: "Parent Interviews (moved)")

    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    %w[1 4].each { |digit| page.find("#notice-#{digit * 64} [data-merge-select]").check }
    page.click_button("Compare & merge")
    page.find("#merge-dialog fieldset", text: "Event to keep").find("label", text: "Parent Interviews").click
    page.find("#merge-dialog button[type=submit]").click

    expect(page.has_text?("Merged 1 event into Parent Interviews (moved).")).to be(true)
    expect(repo.get_notice("1" * 64)).to include(start_date: later, start_time: "09:00", location: "Hall")
  end

  it "keeps a child the other parent added" do
    repo.save_children([{ name: "Mia", year_group: "Year 2" }])
    allow(deps[:config]).to receive(:default_calendar_id).and_return("#{"family" * 12}@group.calendar.google.com")
    page.visit "/settings"
    box = ->(css) { page.evaluate_script("document.querySelector('#{css}').getBoundingClientRect().toJSON()") }
    { 1206 => false, 375 => true }.each do |width, one_column|
      page.current_window.resize_to(width, 900)
      name, year = ["#child-name-0", "#child-year-0"].map(&box)
      expect(name["right"]).to be <= year["left"]
      term, value = [".settings-list dt", ".settings-list dd"].map(&box)
      expect(value["left"] == term["left"]).to be(one_column), "settings columns at #{width}px"
      expect(layout_problems).to eq([]), "settings at #{width}px"
    end
    repo.save_children([{ name: "Mia", year_group: "Year 2" }, { name: "Jack", year_group: "Year 5" }])

    page.find("#child-year-0").select("Year 3")
    page.click_button("Save Children")

    expect(page.has_css?("#child-name-1[value=Mia]")).to be(true)
    expect(repo.family_settings.children)
      .to contain_exactly({ name: "Jack", year_group: "Year 5" }, { name: "Mia", year_group: "Year 3" })
  end
end
