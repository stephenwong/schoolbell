# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Days with no school, in a real browser" do
  include_context "with a real browser"

  let(:repo) { deps[:repo] }
  let(:day) { (Date.today + 9).iso8601 }

  def card(number) = "#notice-#{number.to_s * 64}"
  def answer(number) = repo.get_notice(number.to_s * 64)[:no_school]

  it "asks about a likely title, and saves the box only when it is touched", :aggregate_failures do
    seed_notice("1" * 64, title: "Pupil Free Day for all students and staff", start_date: day)
    seed_notice("2" * 64, title: "Staff learning day", start_date: day)
    sign_in
    BrowserHarness::VIEWPORTS.each_key do |width|
      viewport(width)
      page.visit "/events"
      open_everything
      expect(page).to have_css("#{card(1)} .badge", text: "No school?")
      expect(layout_problems).to eq([])
      screenshot("no-school-card-#{width}")
    end
    expect(axe_violations).to eq([])

    page.visit "/events"
    page.find(card(1)).click_button("Edit")
    page.find(card(1)).fill_in("Location", with: "Hall")
    page.find(card(1)).click_button("Save changes")
    expect(page).to have_css("#{card(1)} .meta-location", text: "Hall")
    expect(answer(1)).to be_nil

    page.find(card(1)).click_button("There is school")
    expect(page).to have_no_css("#{card(1)} .badge", text: "No school")
    expect(answer(1)).to be(false)

    [["check", true], ["uncheck", false]].each do |action, saved|
      page.find(card(2)).click_button("Edit")
      page.find(card(2)).public_send(action, "No school this day")
      page.find(card(2)).click_button("Save changes")
      expect(page).to have_css("#{card(2)} .badge", text: "No school", count: saved ? 1 : 0)
      expect(answer(2)).to be(saved)
    end
  end

  it "saves a day off in Settings", :aggregate_failures do
    repo.save_no_school_dates([{ start_date: "2030-03-04", end_date: "2030-03-08", label: "Year 3 and Year 4 camp week",
                                 year_groups: ["Year 3", "Year 4"] }])
    sign_in
    BrowserHarness::VIEWPORTS.each_key do |width|
      viewport(width)
      page.visit "/settings"
      expect(layout_problems).to eq([])
      screenshot("no-school-settings-#{width}")
    end
    expect(axe_violations).to eq([])

    page.within(page.all(".no-school-row").last) do
      page.fill_in "First day", with: "2030-06-10"
      page.fill_in "What it is", with: "Show day"
      page.check "Year 3"
    end
    page.click_button "Save Dates"

    expect(page).to have_css(".no-school-row", count: 3)
    expect(repo.family_settings.no_school_dates.last)
      .to eq(start_date: "2030-06-10", end_date: nil, label: "Show day", year_groups: ["Year 3"])
  end
end
