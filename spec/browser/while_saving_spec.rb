# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Pressing something else while a save is running" do
  include_context "with a real browser"

  let(:event_card) { "#notice-#{"1" * 64}" }
  let(:routine_card) { "#routine-#{"a" * 64}" }

  before do
    seed_notice("1" * 64, title: "Book Fair", start_date: (Date.today + 5).iso8601)
    seed_notice("2" * 64, title: "Zoo Trip", start_date: (Date.today + 6).iso8601)
    seed_routine("a" * 64, title: "Library Day", year_groups: [])
    allow(mocks[:oauth]).to receive(:refresh_access_token).and_return({ access_token: "ya29.test" })
    %i[sync_event sync_routine].each do |sync|
      allow(mocks[:sync_service]).to receive(sync) do
        wait_without_the_lock { { sync_status: "synced", cal_event_id: "cal-1" } }
      end
    end
    sign_in
    viewport(:desktop)
  end

  it "holds back the event's other buttons until Google has answered" do
    page.visit "/events"
    page.find(event_card).click_button("Add to Calendar")
    %w[Skip Edit].each { |name| expect(page.find(event_card).has_button?(name, disabled: true)).to be(true) }
    expect(page.find("#notice-#{"2" * 64}").has_button?("Skip", disabled: false)).to be(true)
    page.find("summary", text: "Actions").click
    expect(page.has_button?("Skip remaining", disabled: true)).to be(true)

    held_replies << true
    expect(page.has_button?("Skip remaining", disabled: false, visible: :all)).to be(true)
    expect(page.find(event_card).has_button?("Update Calendar", disabled: false)).to be(true)
    expect(deps[:repo].get_notice("1" * 64)).to include(status: "approved", cal_event_id: "cal-1")
    allow(mocks[:sync_service]).to receive(:remove_entry)
    page.accept_confirm { page.find(event_card).click_button("Skip") }
    expect(page.find(event_card).has_button?("Undo")).to be(true)
  end

  it "holds back a routine's open form until Google has answered" do
    page.visit "/routines"
    page.find(routine_card).click_button("Edit")
    page.find(routine_card).click_button("Add to Calendar")
    expect(page.find(routine_card).has_field?("Routine name", disabled: true)).to be(true)
    %w[Skip Edit].each { |name| expect(page.find(routine_card).has_button?(name, disabled: true)).to be(true) }

    held_replies << true
    expect(page.find(routine_card).has_button?("Update Calendar", disabled: false)).to be(true)
  end

  it "shows the event as added when the list was replaced from the merge dialog meanwhile" do
    %w[3 4].each { |digit| seed_notice(digit * 64, title: "Sale #{digit}", start_date: (Date.today + 9).iso8601) }
    page.visit "/events"
    page.find(event_card).click_button("Add to Calendar")
    start_merging
    %w[3 4].each { |digit| page.find("#notice-#{digit * 64} [data-merge-select]").check }
    page.click_button("Compare & merge")
    page.find("#merge-dialog button[type=submit]").click
    expect(page.has_text?("Merged 1 event")).to be(true)

    held_replies << true
    expect(page.has_css?(event_card, text: "In Calendar")).to be(true)
    expect(page.has_css?("[data-count=approved]", exact_text: "1")).to be(true)
  end

  it "shows why a save failed when the list was replaced from the merge dialog meanwhile" do
    %w[3 4].each { |digit| seed_notice(digit * 64, title: "Sale #{digit}", start_date: (Date.today + 9).iso8601) }
    real = BrowserHarness.current_app
    BrowserHarness.current_app = lambda do |env|
      next real.call(env) unless env["PATH_INFO"].end_with?("/approve")

      wait_without_the_lock { [500, { "content-type" => "text/plain" }, ["Google is busy"]] }
    end
    page.visit "/events"
    page.find(event_card).click_button("Add to Calendar")
    start_merging
    %w[3 4].each { |digit| page.find("#notice-#{digit * 64} [data-merge-select]").check }
    page.click_button("Compare & merge")
    page.find("#merge-dialog button[type=submit]").click
    expect(page.has_text?("Merged 1 event")).to be(true)

    held_replies << true
    expect(page.has_text?("Google is busy")).to be(true)
  end

  def merge_into_zoo_trip_while_adding
    page.visit "/events"
    page.find(event_card).click_button("Add to Calendar")
    start_merging
    page.all("[data-merge-select]").each(&:check)
    page.click_button("Compare & merge")
    page.find("#merge-dialog label", text: "Zoo Trip", match: :first).click
    page.find("#merge-dialog button[type=submit]").click
    expect(page.has_text?("Merged 1 event")).to be(true)
  end

  it "shows the kept event as added when the event being added was merged into it meanwhile" do
    merge_into_zoo_trip_while_adding

    held_replies << true
    expect(page.has_css?("#notice-#{"2" * 64}", text: "In Calendar")).to be(true)
    expect(page.has_css?("[data-count=approved]", exact_text: "1")).to be(true)
  end

  it "leaves what is being typed on the kept event alone, and shows it as added once that is saved" do
    merge_into_zoo_trip_while_adding
    kept_card = page.find("#notice-#{"2" * 64}")
    kept_card.click_button("Edit")
    kept_card.fill_in("location", with: "Zoo gate")
    expect(page.has_button?("Skip remaining", disabled: true, visible: :all)).to be(true)

    held_replies << true
    expect(page.has_button?("Skip remaining", disabled: false, visible: :all)).to be(true)
    expect(kept_card.has_field?("location", with: "Zoo gate")).to be(true)
    kept_card.click_button("Save changes")
    expect(page.has_css?("#notice-#{"2" * 64}", text: "In Calendar")).to be(true)
    expect(deps[:repo].get_notice("2" * 64)).to include(location: "Zoo gate", cal_event_id: "cal-1")
  end

  it "shows one card when the other parent merged the event meanwhile" do
    page.visit "/events"
    page.find(event_card).click_button("Add to Calendar")
    expect(page.find(event_card).has_button?("Skip", disabled: true)).to be(true)
    BrowserHarness::APP_LOCK.synchronize { deps[:repo].merge_notice_into("1" * 64, "2" * 64) }

    held_replies << true
    expect(page.has_css?("#notice-#{"2" * 64}", text: "In Calendar")).to be(true)
    expect(page.has_css?(".notice-card", count: 1)).to be(true)
    expect(page.has_css?("[data-count=upcoming]", exact_text: "1")).to be(true)
  end

  it "holds back every event's buttons while the whole list is changing" do
    adding_held_back = -> { page.find(event_card).has_button?("Add to Calendar", disabled: true) }
    allow(deps[:repo]).to receive(:bulk_update_notice_sync).and_wrap_original do |original, *args, **updates|
      wait_without_the_lock { original.call(*args, **updates) }
    end
    page.visit "/events"
    page.find("summary", text: "Actions").click
    page.click_button("Skip remaining")
    expect(adding_held_back.call).to be(true)
    held_replies << true
    expect(page.has_css?("[data-count=skipped]", exact_text: "2")).to be(true)

    BrowserHarness::APP_LOCK.synchronize do
      %w[1 2].each { |digit| deps[:repo].update_notice_sync(digit * 64, status: "pending") }
    end
    page.visit "/events"
    start_merging("Zoo Trip")
    [["Skip 1", "1"], %w[Undo 0]].each do |button, skipped|
      page.click_button(button)
      expect(adding_held_back.call).to be(true), button
      held_replies << true
      expect(page.has_css?("[data-count=skipped]", exact_text: skipped)).to be(true), button
    end
  end

  it "holds back every event's buttons while a merge is running, even with the dialog closed" do
    allow(deps[:repo]).to receive(:merge_notices_batch).and_wrap_original do |original, *args, **options|
      wait_without_the_lock { original.call(*args, **options) }
    end
    %w[3 4].each { |digit| seed_notice(digit * 64, title: "Sale #{digit}", start_date: (Date.today + 9).iso8601) }
    page.visit "/events"
    start_merging
    %w[3 4].each { |digit| page.find("#notice-#{digit * 64} [data-merge-select]").check }
    page.click_button("Compare & merge")
    page.find("#merge-dialog button[type=submit]").click
    page.find("#merge-dialog").click_button("Cancel")
    expect(page.find(event_card).has_button?("Skip", disabled: true)).to be(true)
    page.find("summary", text: "Actions").click
    expect(page.has_button?("Skip remaining", disabled: true)).to be(true)

    held_replies << true
    expect(page.has_text?("Merged 1 event")).to be(true)
    expect(page.find(event_card).has_button?("Skip", disabled: false)).to be(true)
  end

  # The reply replaces the form, so anything typed meanwhile would be lost.
  it "holds back the fields of an open form that the reply will replace" do
    page.visit "/events"
    page.find(event_card).click_button("Edit")
    page.find(event_card).click_button("Add to Calendar")
    expect(page.find(event_card).has_field?("location", disabled: true)).to be(true)
    held_replies << true
    expect(page.find(event_card).has_button?("Update Calendar", disabled: false)).to be(true)

    allow(deps[:repo]).to receive(:bulk_update_notice_sync).and_wrap_original do |original, *args, **updates|
      wait_without_the_lock { original.call(*args, **updates) }
    end
    page.find(event_card).click_button("Edit")
    page.execute_script("document.querySelector('[data-skip-remaining]').click()")
    expect(page.find(event_card).has_field?("location", disabled: true)).to be(true)
    held_replies << true
    expect(page.has_css?("[data-count=skipped]", exact_text: "1")).to be(true)
  end

  it "holds back an open form while another event is merged or becomes a routine" do
    weekday = (Date.today + 7).then { |day| day + { 6 => 2, 0 => 1 }.fetch(day.wday, 0) }
    seed_notice("3" * 64, title: "Band", start_date: weekday.iso8601, likely_routine: true)
    seed_notice("4" * 64, title: "Zoo Excursion", start_date: weekday.iso8601,
                          possible_duplicate_of: "2" * 64, possible_duplicate_title: "Zoo Trip")
    %i[merge_notice_into upsert_routine].each do |change|
      allow(deps[:repo]).to receive(change).and_wrap_original do |original, *args, **options, &check|
        wait_without_the_lock { original.call(*args, **options, &check) }
      end
    end
    page.visit "/events"

    ["Convert to Routine", "Merge into existing"].each_with_index do |name, index|
      page.find(event_card).click_button("Edit")
      page.accept_confirm { page.click_button(name) } if index == 1
      page.click_button(name) if index.zero?
      expect(page.find(event_card).has_field?("location", disabled: true)).to be(true), name
      held_replies << true
      expect(page.has_css?(".notice-card", count: 3 - index)).to be(true), name
    end
  end

  it "keeps the parent in the form when the save is refused" do
    page.visit "/events"
    page.find(event_card).click_button("Edit")
    BrowserHarness::APP_LOCK.synchronize { deps[:repo].merge_notice_into("1" * 64, "2" * 64) }
    page.find(event_card).fill_in("location", with: "Library").send_keys(:enter)
    expect(page.find(event_card).has_text?("Notice not found")).to be(true)
    expect(page.evaluate_script("document.activeElement.name")).to eq("location")
  end

  it "gives the buttons back when the save fails" do
    allow(mocks[:sync_service]).to receive(:sync_event) do
      wait_without_the_lock { raise SchoolBell::Calendar::SyncError, "Google is down" }
    end
    page.visit "/events"
    page.find(event_card).click_button("Add to Calendar")
    expect(page.find(event_card).has_button?("Skip", disabled: true)).to be(true)

    held_replies << true
    expect(page.find(event_card).has_button?("Skip", disabled: false)).to be(true)
    expect(page.find(event_card).has_text?("Could not sync to Google Calendar")).to be(true)
    expect(page.has_no_css?("[data-htmx-error]")).to be(true)
  end
end
