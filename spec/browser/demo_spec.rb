# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Trying the demo in a real browser" do
  include_context "with a real browser"

  before { viewport(:desktop) }

  it "keeps a new name when the event is then added, skipped and brought back" do
    page.visit "/demo"
    card = "#notice-demo-7"
    page.find(card).click_button("Edit")
    page.find(card).fill_in("Event name", with: "Camp in the hills")
    page.find(card).click_button("Save changes")
    page.find(card).click_button("Add to Calendar")
    expect(page.has_css?("#{card}.status-approved .notice-title", exact_text: "Camp in the hills")).to be(true)

    page.find(card).click_button("Skip")
    expect(page.has_css?("#{card} .skipped-title", exact_text: "Camp in the hills")).to be(true)
    page.find(card).click_button("Undo")
    expect(page.has_css?("#{card}.status-approved .notice-title", exact_text: "Camp in the hills")).to be(true)
  end

  it "keeps every other detail that a visitor changes, too" do
    page.visit "/demo"
    card = "#notice-demo-7"
    page.find(card).click_button("Edit")
    details = { "start_date" => "2031-03-04", "end_date" => "2031-03-06", "start_time" => "09:15",
                "end_time" => "14:45", "location" => "Lakeside Hall", "deadline" => "2031-02-20",
                "year_groups" => "Year 5" }
    details.each { |name, value| page.execute_script(<<~JS) }
      document.querySelector("#{card} .form-grid [name='#{name}']").value = "#{value}";
    JS
    boxes = ["All day", "Action needed"].to_h { |label| [label, !page.find(card).find_field(label).checked?] }
    boxes.each { |label, tick| page.find(card).public_send(tick ? :check : :uncheck, label) }
    page.find(card).click_button("Save changes")
    page.find(card).click_button("Add to Calendar")
    expect(page.has_css?("#{card}.status-approved")).to be(true)

    kept = details.keys.to_h do |name|
      [name, page.evaluate_script("document.querySelector('#{card} .form-grid [name=#{name}]').value")]
    end
    expect(kept).to eq(details)
    page.find(card).click_button("Edit")
    expect(boxes.to_h { |label, _| [label, page.find(card).find_field(label).checked?] }).to eq(boxes)
  end

  it "keeps an added event added after a change to its details" do
    page.visit "/demo"
    page.find("#notice-demo-7").click_button("Add to Calendar")
    page.find("#notice-demo-7").click_button("Edit")
    page.find("#notice-demo-7").fill_in("Location", with: "Library")
    page.find("#notice-demo-7").click_button("Save changes")
    expect(page.has_css?("#notice-demo-7.status-approved .meta-location", exact_text: "Library")).to be(true)
  end

  it "skips only the events still waiting when Skip remaining is pressed" do
    page.visit "/demo"
    added = page.find("[data-count=approved]").text.to_i
    page.find("#notice-demo-7").click_button("Add to Calendar")
    expect(page.has_css?("[data-count=approved]", exact_text: (added + 1).to_s)).to be(true)
    page.find("summary", text: "Actions").click
    page.click_button("Skip remaining")

    expect(page.has_css?("[data-count=pending]", exact_text: "0")).to be(true)
    expect(page.has_css?("[data-count=approved]", exact_text: (added + 1).to_s)).to be(true)
    expect(page.has_css?("#notice-demo-7.status-approved")).to be(true)
  end

  it "keeps a routine's changes in the same way" do
    page.visit "/demo/routines"
    card = "routine-demo-r-6"
    page.find("##{card}").click_button("Edit")
    page.find("##{card}").fill_in("Routine name", with: "Recorder group")
    page.find("##{card}").check("Fri")
    page.find("##{card}").fill_in("Term / label", with: "Summer term")
    page.find("##{card}").fill_in("Morning reminder", with: "06:30")
    page.find("##{card}").check("No evening reminder")
    page.find("##{card}").click_button("Save changes")
    page.find("##{card}").click_button("Add to Calendar")

    expect(page.has_css?("##{card}.status-synced .notice-title", exact_text: "Recorder group")).to be(true)
    expect(page.find("##{card} .meta-time").text).to include("Fri")
    page.find("##{card}").click_button("Skip")
    page.find("##{card}").click_button("Undo")
    expect(page.has_css?("##{card}.status-synced .notice-title", exact_text: "Recorder group")).to be(true)
    page.find("##{card}").click_button("Edit")
    expect(["Term / label", "Morning reminder"].map { |label| page.find("##{card}").find_field(label).value })
      .to eq(["Summer term", "06:30"])
    expect(page.find("##{card}").has_checked_field?("No evening reminder")).to be(true)
  end

  it "keeps the week chosen for a fortnightly routine, and forgets it for another choice", :aggregate_failures do
    page.visit "/demo/routines"
    card = page.find("#routine-demo-r-7")
    expect(card.has_text?("Next: Thu 17 Oct 2030")).to be(true)
    card.click_button("Change to Thu 24 Oct 2030")
    expect(page.has_css?("#routine-demo-r-7", text: "Next: Thu 24 Oct 2030")).to be(true)
    page.find("#routine-demo-r-7").click_button("Skip")
    page.find("#routine-demo-r-7").click_button("Undo")
    expect(page.has_css?("#routine-demo-r-7", text: "Next: Thu 24 Oct 2030")).to be(true)

    %w[Monthly Fortnightly].each do |choice|
      card = page.find("#routine-demo-r-7")
      card.click_button("Edit")
      card.choose(choice)
      card.choose("Third") if choice == "Monthly"
      card.click_button("Save changes")
      words = choice == "Monthly" ? "Third Thu of the month" : "Which week is it on?"
      expect(page.has_css?("#routine-demo-r-7", text: words)).to be(true)
    end
  end
end
