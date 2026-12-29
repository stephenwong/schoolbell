# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

# BL-008: routines that are on every second week, or once a month.
RSpec.describe "Choosing how often a routine is on" do
  include_context "with a real browser"

  let(:repo) { deps[:repo] }
  let(:fp) { "a" * 64 }

  before do
    # A Friday in the spring holidays. Term 4 starts on Monday 11 October.
    allow(Date).to receive(:today).and_return(Date.new(2027, 10, 1))
    seed_routine(fp, title: "Library", days_of_week: ["MO"], year_groups: [], effective_label: nil,
                     start_date: "2027-10-11", end_date: "2027-12-17")
    sign_in
    repo.finish_guide("sub-parent-1")
    viewport(:desktop)
    page.visit "/routines"
  end

  def card = page.find("#routine-#{fp}")
  def message?(text) = page.has_css?("[data-routine-choice-error]", text: text)

  def nothing_sent?
    page.driver.browser.network.wait_idle
    page.driver.browser.network.traffic.none? { |exchange| exchange.request&.method == "POST" }
  end

  it "asks for the week of the month and one weekday before it sends the form", :aggregate_failures do
    page.click_button("+ Add Routine")
    form = page.find("#add-routine-drawer")
    form.fill_in("Routine name", with: "Assembly")
    expect(form.has_checked_field?("Weekly")).to be(true)
    expect(form.has_no_field?("Last")).to be(true)
    form.check("Tue")
    form.check("Fri")
    form.choose("Monthly")
    form.click_button("Save Routine")
    expect(message?("Choose which week of the month the routine is on")).to be(true)
    expect(page.has_css?(".month-week-fieldset:focus")).to be(true)

    form.choose("Last")
    form.click_button("Save Routine")
    expect(message?("Choose only one weekday for a monthly routine")).to be(true)
    expect(page.has_css?("[data-routine-choice-error]", count: 1)).to be(true)
    expect(nothing_sent?).to be(true)
    expect(axe_violations).to eq([])

    form.uncheck("Tue")
    form.click_button("Save Routine")
    expect(page.has_css?(".notice-card", text: "Last Fri of the month")).to be(true)
  end

  it "saves a new choice from the card, then asks which week it is on" do
    card.click_button("Edit")
    card.choose("Fortnightly")
    card.click_button("Save changes")
    expect(card.has_text?("Which week is it on? Choose its next date.")).to be(true)
    expect(card.has_no_button?("Add to Calendar")).to be(true)
    expect(axe_violations).to eq([])
    # Only a week button moves the focus. By now the new card has settled.
    expect(page.has_no_css?(".routine-week :focus")).to be(true)

    card.find_button("Mon 18 Oct").send_keys(:enter)
    expect(page.has_css?("#routine-#{fp} .routine-week span:focus", text: "Next: Mon 18 Oct")).to be(true)
    expect(card.has_button?("Add to Calendar")).to be(true)
    card.click_button("Change to Mon 11 Oct")
    expect(card.has_text?("Next: Mon 11 Oct")).to be(true)
    expect(repo.get_routine(fp)).to include(repeats: "fortnightly", fortnight_from: "2027-10-11")
  end

  it "leaves a newer choice alone when only the name was changed here" do
    repo.update_routine_fields(fp, { repeats: "monthly", month_week: 2 })
    card.click_button("Edit")
    # A choice that is put back isn't a change.
    %w[Monthly First Weekly].each { |choice| card.choose(choice) }
    card.fill_in("Routine name", with: "Library borrowing")
    card.click_button("Save changes")

    expect(page.has_css?("#routine-#{fp}", text: "Second Mon of the month")).to be(true)
    expect(repo.get_routine(fp)).to include(title: "Library borrowing", repeats: "monthly", month_week: 2)
  end
end
