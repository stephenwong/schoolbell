# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "What to bring or wear, in a real browser" do
  include_context "with a real browser"

  let(:day) { (Date.today + 9).iso8601 }
  let(:idea) { "Swimmers, towel, goggles and a warm change of clothes for afterwards" }

  before do
    seed_notice("1" * 64, title: "Swimming Carnival", start_date: day, prep_idea: idea)
    seed_notice("2" * 64, title: "Harmony Day", start_date: day, prep_notes: "Wear orange")
    seed_notice("3" * 64, title: "Harmony Day Picnic", start_date: day, prep_notes: "Wear green")
    sign_in
  end

  def card(number) = "#notice-#{number.to_s * 64}"

  it "shows the idea with its note, fits every width, and drops the note once the words are changed" do
    BrowserHarness::VIEWPORTS.each_key do |width|
      viewport(width)
      page.visit "/events"
      expect(page).to have_css("#{card(1)} .prep-callout", text: "AI-generated, not from the newsletter")
      expect(layout_problems).to eq([])
      # A line without its own grid row squeezes the title to a letter wide.
      title_width = page.evaluate_script("document.querySelector('#{card(1)} .notice-title').offsetWidth")
      expect([width, title_width > 100]).to eq([width, true])
      screenshot("prep-#{width}")
    end

    page.find(card(1)).click_button("Use this")
    expect(page).to have_no_css("#{card(1)} .prep-callout-use")
    screenshot("prep-used")

    page.find(card(1)).click_button("Edit")
    expect(page).to have_css("#{card(1)} .prep-box-note")
    screenshot("prep-used-edit")
    page.find(card(1)).fill_in("What to bring or wear", with: "Towel")
    expect(page).to have_no_css("#{card(1)} .prep-box-note")
  end

  it "offers a choice of note when two cards are merged" do
    viewport(:phone)
    page.visit "/events"
    start_merging("Harmony Day", "Harmony Day Picnic")
    page.find("[data-merge-open]").click

    expect(page).to have_css("#merge-dialog legend", text: "What to bring or wear")
    screenshot("prep-merge")
  end
end
