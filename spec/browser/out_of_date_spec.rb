# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

# BL-037: routines whose entry in Google Calendar is out of date.
RSpec.describe "Updating routines in the calendar" do
  include_context "with a real browser"

  let(:titles) { { "a" => "Library", "b" => "Sport", "c" => "Band", "d" => "Chess" } }
  let(:sent) { [] }
  # What Google does with a routine, by title, when it isn't simply updated.
  let(:google) { {} }

  before do
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_routine) do |routine|
      sent << [routine[:title], routine[:skip_dates].any?]
      google.fetch(routine[:title], -> {}).call
      { sync_status: "updated", cal_event_id: "cal-1" }
    end
    sign_in
    mocks[:store].clear
    deps[:repo].finish_guide("sub-parent-1")
    viewport(:desktop)
  end

  # Added before SchoolBell kept a copy, so its holidays are still to be skipped.
  def seed_routines(*ids)
    ids.each do |id|
      seed_routine(id * 64, title: titles[id], days_of_week: ["WE"], status: "synced", sync_status: "synced",
                            cal_event_id: "cal-#{id}", start_date: Date.today.iso8601, end_date: nil)
    end
  end

  def row(id) = page.find("#routine-#{id * 64}")
  def result?(text) = page.has_css?("[data-bulk-result]:focus", text: text)
  def switched_off = page.evaluate_script("Array.from(document.querySelectorAll('[inert]'), (el) => el.className)")

  it "updates them one at a time, then takes the parent to each one that wasn't" do
    seed_routines(*titles.keys)
    google.merge!("Sport" => -> { wait_without_the_lock { nil } },
                  "Band" => -> { raise SchoolBell::Calendar::SyncError.new("no", status_code: 400) })
    page.visit "/routines/out_of_date"
    look_at("out-of-date")
    row("a").check("Also on days with no school")
    deps[:repo].update_routine_fields("d" * 64, { reminder_time: "09:15" })
    page.click_button("Update all 4")

    expect(page.has_css?("[data-bulk-progress][role=status]", exact_text: "Updating 4 of 4")).to be(true)
    expect(page.has_css?("[data-bulk-stop]:focus")).to be(true)
    expect(switched_off).to contain_exactly("notice-list", "update-all-controls")
    held_replies << true
    expect(result?("Updated 2 routines. 2 weren't updated.")).to be(true)
    expect(switched_off).to eq([])
    expect(sent).to eq([["Band", true], ["Library", false], ["Sport", true]])
    expect(row("a").has_text?("Up to date in your calendar.")).to be(true)
    look_at("out-of-date-some-left")

    page.click_button("Show why")
    expect(page.has_css?("#routine-#{"c" * 64} .alert-danger:focus")).to be(true)
    google.clear
    row("c").click_button("Update Calendar")
    expect(page.has_css?("#routine-#{"c" * 64} .out-of-date-message:focus")).to be(true)
    expect(page.has_button?("Update all 1")).to be(true)
    page.click_button("Show why")
    expect(page.has_css?("#routine-#{"d" * 64} .out-of-date-message:focus", text: "This has changed")).to be(true)
    page.click_button("Update all 1")
    expect(result?("Updated 1 routine.")).to be(true)
    expect(page.has_no_button?("Update all")).to be(true)
  end

  it "leaves out a row whose own update is still being saved" do
    seed_routines("a", "b")
    google["Library"] = -> { wait_without_the_lock { nil } }
    page.visit "/routines/out_of_date"
    row("a").click_button("Update Calendar")
    expect(page.has_css?("#routine-#{"a" * 64} .out-of-date-form button[disabled]")).to be(true)
    page.click_button("Update all 2")
    expect(page.has_css?("[data-bulk-result]:focus", exact_text: "Updated 1 routine.")).to be(true)
    held_replies << true
    expect(row("a").has_text?("Up to date in your calendar.")).to be(true)
  end

  it "stops when asked, and when the sign-in has expired" do
    seed_routines("a", "b")
    google["Library"] = -> { wait_without_the_lock { nil } }
    page.visit "/routines/out_of_date"
    page.click_button("Update all 2")
    page.click_button("Stop")
    held_replies << true
    expect(result?("Updated 1 routine. Stopped with 1 not tried yet.")).to be(true)

    google["Sport"] = -> { raise SchoolBell::Auth::InvalidGrantError }
    seed_routines("c")
    page.visit "/routines/out_of_date"
    google["Band"] = google["Sport"]
    page.click_button("Update all 2")
    expect(result?("No routines were updated. 1 wasn't updated. Stopped with 1 not tried yet.")).to be(true)
  end

  it "shows how many are left on Events as soon as a day off changes" do
    day = (Date.today..).find { |date| date.wednesday? && !no_events.off?(date, []) }
    seed_routines("a")
    skips = no_events.skips_for(deps[:repo].get_routine("a" * 64))
    sent = deps[:repo].get_routine("a" * 64).merge(skip_dates: skips.dates.map(&:iso8601),
                                                   covered_until: skips.covered_until.iso8601)
    deps[:repo].update_routine_sync("a" * 64, sync_status: "synced", cal_event_id: "cal-a", sent: sent)
    seed_notice("e" * 64, title: "Pupil Free Day", start_date: day.iso8601, no_school: true, status: "skipped",
                          sync_status: "unsynced")
    page.visit "/events"
    page.find("[data-status-filter=skipped]").click
    expect(page.has_no_css?("#calendar-prompt a")).to be(true)
    page.find("#notice-#{"e" * 64}").click_button("Undo")

    expect(page.has_css?("#calendar-prompt", text: "1 routine in your calendar is out of date.")).to be(true)
    look_at("calendar-prompt")
    page.click_link("Check and update")
    expect(row("a").has_text?("Will skip #{day.strftime("%a %-d %b")}")).to be(true)
  end

  def no_events = SchoolBell::NoSchool.new(events: [], dates: [], children: [])

  def look_at(name)
    %i[desktop tablet phone].each do |size|
      viewport(size)
      screenshot("#{name}-#{size}")
      expect(layout_problems).to eq([])
      expect(axe_violations).to eq([]) unless size == :tablet
    end
  end
end
