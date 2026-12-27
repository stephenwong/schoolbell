# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/admin_events_context"

# "No school coming up" on This week, and the reminders to arrange care.
RSpec.describe "Reminders to arrange care" do
  include_context "signed-in events page"

  let(:repo) { deps[:repo] }
  let(:calendar) { mocks[:sync_service] }
  # A Tuesday in Term 2.
  let(:today) { Date.new(2027, 6, 1) }
  let(:friday) { "2027-06-18" }

  before do
    allow(Date).to receive(:today).and_return(today)
    stub_refresh_access_token(mocks[:oauth])
    repo.save_children([{ name: "Mia", year_group: "Year 3" }])
    repo.save_no_school_dates([{ start_date: friday, label: "Show day", year_groups: [] }])
    allow(calendar).to receive_messages(add_care_reminder: { cal_event_id: "care-1" }, remove_reminder: nil)
  end

  def page = Nokogiri::HTML(last_response.body)
  def text(node) = node&.text.to_s.gsub(/[[:space:]]+/, " ").strip
  def saved = repo.family_settings.care_reminders

  # Opens the page and reads the section about days off.
  def list
    get "/week"
    expect(last_response.status).to eq(200)
    page.css("#week-no-school li").map { |row| text(row) }
  end

  def press(action, date = friday, htmx: false)
    post_with_csrf("/week/#{action}", { "date" => date }, csrf: csrf, htmx: htmx)
    follow_redirect! if last_response.redirect?
    [last_response.status, text(page.at_css("[autofocus]"))]
  end

  it "adds one from the list and takes it out again", :aggregate_failures do
    expect(list).to eq(["King's Birthday Mon 14 Jun Mia Remind me to arrange care",
                        "Show day Fri 18 Jun Mia Remind me to arrange care"])

    expect(text(page.at_css("#week-coming-up p"))).to start_with("Nothing else yet.")
    expect(press("care_reminder")).to eq([200, "Reminder set for Fri 4 Jun at 7:30 PM."])
    expect(repo.family_settings.guide_finished?("sub-parent-1")).to be(true)
    expect(calendar).to have_received(:add_care_reminder)
      .with({ date: friday, title: "Arrange care: Show day, Fri 18 June (Mia)", remind_on: "2027-06-04" })
    expect(list.last).to eq("Show day Fri 18 Jun Mia Reminder set for Fri 4 Jun Remove")

    expect(press("care_reminder_remove")).to eq([200, "Reminder removed."])
    expect(calendar).to have_received(:remove_reminder).with("care-1")
    expect([saved, list.last]).to eq([{}, "Show day Fri 18 Jun Mia Remind me to arrange care"])
  end

  it "calls Google once for one added twice, and not for a day that has changed", :aggregate_failures do
    2.times { expect(press("care_reminder").first).to eq(200) }
    expect(calendar).to have_received(:add_care_reminder).once

    [%w[care_reminder 2027-06-16], %w[care_reminder nonsense], %w[care_reminder_remove 2027-06-16]].each do |request|
      expect(press(*request)).to eq([422, "This day has changed. Check it and try again."])
    end
    expect(calendar).to have_received(:add_care_reminder).once
    expect(calendar).not_to have_received(:remove_reminder)
  end

  it "says so when Google refuses, and keeps what is saved", :aggregate_failures do
    allow(calendar).to receive(:add_care_reminder).and_raise(SchoolBell::Calendar::SyncError.new("down"))
    expect(press("care_reminder")).to eq([502, "Could not sync to Google Calendar. Please try again."])
    expect(saved).to eq({})

    allow(calendar).to receive(:add_care_reminder).and_return({ cal_event_id: "care-1" })
    press("care_reminder")
    allow(calendar).to receive(:remove_reminder).and_raise(SchoolBell::Auth::InvalidGrantError)
    status, message = press("care_reminder_remove")
    expect([status, message]).to eq([401, "Google Calendar authorization expired. Please reconnect."])
    expect(page.at_css(".alert-danger a")["href"]).to eq("/auth/login?reconsent=1")
    expect(saved.keys).to eq([friday])
  end

  it "opens This week when the address of a refused button is opened again" do
    addresses = %w[care_reminder care_reminder_remove].map do |action|
      get "/week/#{action}"
      last_response.headers["location"]
    end

    expect(addresses).to all(end_with("/week"))
  end

  it "shows the same days off when Google refuses", :aggregate_failures do
    seed_notice("a" * 64, title: "Pupil Free Day", start_date: "2027-06-04", year_groups: [], no_school: true,
                          status: "approved")
    seed_notice("b" * 64, title: "Staff Day", start_date: "2027-06-10", year_groups: [], no_school: true,
                          status: "approved")
    rows = -> { page.css(".week-day .week-row, #week-no-school li").map { |row| text(row) } }
    list
    before = rows.call
    allow(calendar).to receive(:add_care_reminder).and_raise(SchoolBell::Calendar::SyncError.new("down"))

    expect(press("care_reminder").first).to eq(502)
    expect(rows.call).to eq(before)
    expect(before.grep(/Pupil Free Day|Staff Day/).size).to eq(2)
  end

  it "keeps listing one whose day has no row of its own" do
    press("care_reminder")
    repo.save_no_school_dates([{ start_date: "2027-06-17", end_date: friday, label: "Show day", year_groups: [] }])
    joined = list
    repo.save_no_school_dates([])

    expect(joined.last(2)).to eq(["Show day Thu 17 Jun to Fri 18 Jun Mia Remind me to arrange care",
                                  "Reminder about Fri 18 Jun. Remove"])
    expect(list.last).to eq("Reminder about Fri 18 Jun. There is school that day now. Remove")
    allow(Date).to receive(:today).and_return(Date.new(2027, 6, 19))
    expect(list).to eq([])
    expect(text(page.at_css("#week-coming-up p"))).to start_with("Nothing yet.")
  end

  it "keeps the other parent's, whether it is added or taken out at the same time", :aggregate_failures do
    { "2027-06-17" => "e0", friday => "e1" }.each do |date, id|
      repo.save_care_reminder(date, event_id: id, remind_on: "2027-06-04", now: Time.utc(2027, 6, 1))
    end
    expect(saved.transform_values { |reminder| reminder[:event_id] }).to eq("2027-06-17" => "e0", friday => "e1")

    # Taken out and added back while this parent's removal was on its way.
    allow(calendar).to receive(:remove_reminder) do
      repo.save_care_reminder(friday, event_id: "e1", remind_on: "2027-06-04", now: Time.utc(2027, 6, 1, 0, 0, 1))
    end
    press("care_reminder_remove")
    expect(saved.keys).to eq(["2027-06-17", friday])

    repo.save_care_reminder("2027-07-01", event_id: "e3", remind_on: "2027-06-20", now: Time.utc(2027, 6, 18))
    expect(saved.keys).to eq([friday, "2027-07-01"])
  end

  it "asks about a day that nobody has answered, with a link and no button" do
    seed_notice("a" * 64, title: "Pupil Free Day", start_date: "2027-06-10", year_groups: [])
    seed_notice("b" * 64, title: "Student Free Day", start_date: "2027-06-04", year_groups: [], status: "approved")

    expect(list.first).to eq("Pupil Free Day No school? Thu 10 Jun Mia")
    expect(page.at_css("#week-no-school a")["href"]).to include("a" * 64)
    expect(text(page.at_css(".week-day .week-row"))).to include("Student Free Day No school?")
  end

  it "offers it beside a day off in this week, without repeating the day", :aggregate_failures do
    seed_notice("a" * 64, title: "Pupil Free Day", start_date: "2027-06-04", year_groups: [], no_school: true,
                          status: "approved")
    repo.save_no_school_dates([{ start_date: "2027-06-07", label: nil, year_groups: ["Year 3"] }])
    expect(list.size).to eq(1)

    rows = page.css(".week-day .week-row").map { |row| text(row) }
    expect(rows).to eq(["Pupil Free Day No school Mia All day Remind me to arrange care",
                        "No school Mia Remind me to arrange care"])
    expect(press("care_reminder", "2027-06-04").first).to eq(200)
  end

  it "says Google Calendar may still send reminders only while a routine is out of date" do
    allow(Date).to receive(:today).and_return(Date.new(2027, 7, 6))
    routine = { days_of_week: ["TU"], start_date: "2027-04-27", end_date: "2027-07-02", status: "synced",
                sync_status: "synced", cal_event_id: "cal-1" }
    notes = { "a" => routine, "b" => routine.merge(end_date: "2027-09-24") }.map do |id, fields|
      seed_routine(id * 64, **fields)
      get "/week"
      text(page.at_css(".week-holidays")).include?("may still send")
    end

    expect(notes).to eq([false, true])
  end
end
