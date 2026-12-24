# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Typing in a card's edit form" do
  include_context "with a real browser"

  let(:sent_to_google) { [] }

  before do
    seed_notice("1" * 64, title: "Book Fair", start_date: (Date.today + 5).iso8601)
    seed_notice("2" * 64, title: "Zoo Trip", start_date: (Date.today + 6).iso8601)
    seed_notice("3" * 64, title: "Swimming", start_date: (Date.today + 7).iso8601)
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_event) do |notice|
      sent_to_google << notice[:title]
      { sync_status: "synced", cal_event_id: "cal-1" }
    end
    deps[:repo].finish_guide("sub-parent-1")
    sign_in
    viewport(:desktop)
  end

  def card(digit) = page.find("#notice-#{digit * 64}")

  def start_typing(digit, text)
    card(digit).click_button("Edit") if card(digit).has_no_field?("title", wait: 0)
    card(digit).fill_in("title", with: text)
  end

  def focused = page.evaluate_script("document.activeElement.id")

  it "goes on undisturbed when another card's save finishes" do
    page.visit "/events"
    start_typing("2", "Zoo Trip with Year 3")
    press_from_script("1", "Skip")
    expect(page.has_css?("[data-count=skipped]", exact_text: "1")).to be(true)
    expect(focused).to eq("notice-#{"2" * 64}-title")
    expect(card("2").has_field?("title", with: "Zoo Trip with Year 3")).to be(true)
  end

  it "goes on undisturbed when the other card moves to a new place in the list" do
    page.visit "/events"
    card("1").click_button("Edit")
    page.execute_script("document.getElementById('notice-#{"1" * 64}-start_date').value = '#{Date.today + 9}'")
    start_typing("2", "Zoo Trip with Year 3")
    press_from_script("1", "Save changes")
    expect(page.has_css?(".notice-card:nth-of-type(1)", text: "Book Fair")).to be(true)
    expect(focused).to eq("notice-#{"2" * 64}-title")
  end

  it "goes on undisturbed on Routines too" do
    %w[a b].each { |id| seed_routine(id * 64, title: "Routine #{id}", year_groups: []) }
    page.visit "/routines"
    page.find("#routine-#{"a" * 64}").click_button("Edit")
    page.find("#routine-#{"a" * 64}").fill_in("title", with: "Library Day")
    page.execute_script(%(document.querySelector('#routine-#{"b" * 64} [hx-post$="/skip"]').click()))
    expect(page.has_css?("[data-routine-count=skipped]", exact_text: "1")).to be(true)
    expect(focused).to include("title")
  end

  it "asks before another button on the card throws the changes away" do
    page.visit "/events"
    start_typing("1", "Book Fair in the library")
    page.dismiss_confirm("You haven't saved your changes. Carry on without them?") do
      card("1").click_button("Add to Calendar")
    end
    expect(card("1").has_field?("title", with: "Book Fair in the library")).to be(true)
    expect(sent_to_google).to eq([])

    page.accept_confirm { card("1").click_button("Add to Calendar") }
    expect(card("1").has_text?("In Calendar")).to be(true)
    expect(sent_to_google).to eq(["Book Fair"])
  end

  it "asks before a button for the whole list throws the changes away" do
    page.visit "/events"
    start_typing("1", "Book Fair in the library")
    page.find("summary", text: "Actions").click
    page.dismiss_confirm { page.click_button("Skip remaining") }
    page.find("summary", text: "Actions").click
    page.dismiss_confirm { page.click_button("Clean up duplicates") }
    expect(card("1").has_field?("title", with: "Book Fair in the library")).to be(true)
    expect(page.has_button?("Clean up duplicates", disabled: false)).to be(true)
  end

  it "doesn't ask when nothing was changed, the form was closed again, or the changes are being saved" do
    page.visit "/events"
    card("1").click_button("Edit")
    card("1").click_button("Add to Calendar")
    expect(card("1").has_text?("In Calendar")).to be(true)

    start_typing("2", "Zoo Trip with Year 3")
    card("2").click_button("Edit")
    card("2").click_button("Skip")
    expect(card("2").has_button?("Undo")).to be(true)

    start_typing("3", "Swimming lesson")
    card("3").click_button("Save changes")
    expect(card("3").has_css?(".notice-title", text: "Swimming lesson")).to be(true)
  end

  it "makes the event a timed one when a start time is typed" do
    page.visit "/events"
    card("1").click_button("Edit")
    change_start_time("1", "19:00")
    card("1").click_button("Save changes")
    expect(card("1").has_css?(".meta-time", text: "7:00 PM")).to be(true)
    expect(deps[:repo].get_notice("1" * 64)).to include(start_time: "19:00", all_day: false)
  end

  it "leaves the event all day when the start time is taken out again" do
    page.visit "/events"
    card("1").click_button("Edit")
    change_start_time("1", "19:00")
    change_start_time("1", "")
    card("1").fill_in("location", with: "Hall")
    card("1").click_button("Save changes")
    expect(card("1").has_css?(".meta-location", text: "Hall")).to be(true)
    expect(card("1").has_css?(".meta-time", text: "All day")).to be(true)
    expect(deps[:repo].get_notice("1" * 64)).to include(start_time: nil, all_day: true)
  end

  def change_start_time(digit, value)
    page.execute_script(<<~JS)
      const time = document.getElementById("notice-#{digit * 64}-start_time");
      time.value = "#{value}";
      time.dispatchEvent(new Event("change", { bubbles: true }));
    JS
  end

  # A mouse click would move the focus itself, so press the button as a late reply would find it.
  def press_from_script(digit, name)
    page.execute_script(<<~JS)
      Array.from(document.querySelectorAll("#notice-#{digit * 64} button"))
        .find((button) => button.textContent.trim() === #{name.to_json}).click();
    JS
  end
end
