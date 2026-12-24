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

  it "compares two selected events in the merge dialog" do
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    page.all("[data-merge-select]", minimum: 2).first(2).each(&:check)
    page.click_button("Compare & merge")
    expect(page.has_css?("dialog#merge-dialog[open]", text: "P&C Meeting")).to be(true)
  end

  it "keeps a tick for merging when the ticked event is edited" do
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    ["P&C Meeting", "Book Fair"].each { |title| page.find("[aria-label='Select #{title} to merge']").check }

    card = page.find("#notice-#{"2" * 64}")
    card.click_button("Edit")
    card.fill_in("title", with: "Book Fair stall")
    card.click_button("Save changes")

    expect(page.has_css?(".notice-card.is-merge-selected", text: "Book Fair stall")).to be(true)
    expect(page.has_css?("[data-merge-count]", exact_text: "2")).to be(true)
    expect(page.find("[aria-label='Select Book Fair stall to merge']")).to be_checked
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
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Select to merge")
    page.all("[data-merge-select]").each(&:check)
    page.find("[data-status-filter=skipped]").click
    page.find("[data-merge-select]").check
    page.click_button("Compare & merge")

    expect(page.find("#merge-dialog").text).to include("Until 2:30 PM", "9:00 AM – 2:30 PM", "All day")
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
      page.find("summary", text: "Actions").click
      page.click_button("Select to merge")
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

  it "blocks saving a routine with no weekday" do
    page.visit "/routines"
    page.find("summary, button", text: "Add Routine", match: :first).click
    page.fill_in("title", with: "Library Day", match: :first)
    page.click_button("Save Routine")
    expect(page.has_css?("[data-routine-weekday-error]", text: "Select at least one weekday")).to be(true)
  end
end
