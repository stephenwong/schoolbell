# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../../support/fake_deps"

RSpec.describe "Routines whose calendar entry is out of date" do
  include_context "rack app with fake deps"

  let(:repo) { deps[:repo] }
  let(:fp) { "a" * 64 }
  # A Monday in Term 1.
  let(:today) { Date.new(2027, 2, 8) }
  let(:sent) { [] }

  before do
    allow(Date).to receive(:today).and_return(today)
    sign_in_via_callback(mocks[:oauth])
    repo.finish_guide("sub-parent-1")
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_routine) do |payload|
      sent << payload[:skip_dates]
      { sync_status: "updated", cal_event_id: payload[:cal_event_id] || "cal-1" }
    end
    seed_routine(fp, title: "Library", days_of_week: ["MO"], start_date: "2027-02-08", end_date: "2027-03-22",
                     effective_label: "Term 1")
    press("/routines/#{fp}/sync")
    sent.clear
  end

  def press(path, params = {}, htmx: true) = post_with_csrf(path, params, csrf: csrf, htmx: htmx)
  def page = Nokogiri::HTML(last_response.body)
  def text(node) = node&.text.to_s.gsub(/[[:space:]]+/, " ").strip
  def day_off(iso, id = "e") = seed_notice(id * 64, title: "Pupil Free Day", start_date: iso, no_school: true)
  def routine = repo.get_routine(fp)

  # The rows that the page offers: { title => [changes] }.
  def rows
    get "/routines/out_of_date"
    expect(last_response.status).to eq(200)
    page.css(".out-of-date-row").to_h do |row|
      [text(row.at_css("h3")), row.css(".out-of-date-changes li").map { |change| text(change) }]
    end
  end

  # The fields that a row would send, with the box as this parent left it.
  def form(id = fp, box: nil)
    row = page.at_css("#routine-#{id}")
    fields = { "version" => row.at_css("[name=version]")["value"], "changed" => "",
               "runs_without_school" => row.at_css("[type=checkbox]")["checked"] ? "1" : "0" }
    return fields if box.nil?

    fields.merge("changed" => "runs_without_school", "runs_without_school" => box ? "1" : "0")
  end

  def update(fields, id = fp)
    press("/routines/out_of_date/#{id}", fields)
    expect(last_response.status).to eq(200)
    row = page.at_css("article")
    [row["data-updated"], text(row.at_css(".out-of-date-message"))]
  end

  it "lists what changes, updates it, and then has nothing left", :aggregate_failures do
    expect(rows).to eq({})
    expect(text(page.at_css("main"))).to include("up to date")
    day_off("2027-03-01")
    repo.update_routine_fields(fp, { reminder_time: "08:00" })

    expect(rows).to eq("Library" => ["New time: 8:00 AM", "Will skip Mon 1 Mar"])
    expect(text(page.at_css(".out-of-date-row"))).to include("may go back to normal")
    expect(update(form)).to eq(["true", "Up to date in your calendar."])
    expect(sent).to eq([["2027-03-01"]])
    expect(rows).to eq({})
  end

  it "asks about a new evening reminder without warning about single days", :aggregate_failures do
    expect(rows).to eq({})
    repo.update_routine_fields(fp, { evening_time: "none" })

    expect(rows).to eq("Library" => ["No evening reminder"])
    expect(text(page.at_css(".out-of-date-row"))).not_to include("may go back to normal")
    expect(update(form)).to eq(["true", "Up to date in your calendar."])
    expect(repo.get_routine(fp)).to include(evening_time: "none")
    expect(rows).to eq({})
  end

  it "shows a new list first, and sends it on the second press" do
    day_off("2027-03-01")
    rows
    old = form
    day_off("2027-03-08", "f")

    expect(update(old)).to eq(["false", "This has changed. Check it and press Update again."])
    expect(text(page.at_css(".out-of-date-changes"))).to eq("Will skip Mon 1 Mar and Mon 8 Mar")
    expect(sent).to eq([])
    expect(update(form).first).to eq("true")
    expect(sent).to eq([%w[2027-03-01 2027-03-08]])
  end

  it "saves the box only when it was changed here, and before Google is called" do
    day_off("2027-03-01")
    rows
    expect(update(form(box: true))).to eq(["true", "Up to date in your calendar."])
    # Nothing had been skipped yet, so there was nothing to send.
    expect([sent, routine[:runs_without_school]]).to eq([[], true])
  end

  it "keeps the other parent's tick, and doesn't call Google again" do
    day_off("2027-03-01")
    rows
    opened = form
    repo.update_routine_fields(fp, { runs_without_school: true })
    press("/routines/#{fp}/sync")
    sent.clear

    expect(update(opened)).to eq(["true", "Up to date in your calendar."])
    expect([sent, routine[:runs_without_school]]).to eq([[], true])
  end

  it "says so when a tick was dropped because the other parent changed and updated the routine" do
    day_off("2027-03-01")
    rows
    opened = [form(box: true), form(box: false)]
    repo.update_routine_fields(fp, { reminder_time: "08:00" })
    press("/routines/#{fp}/sync")
    sent.clear

    expect(opened.map { |fields| update(fields) })
      .to eq([["false", "This routine has changed. Check it on the Routines page."],
              ["true", "Up to date in your calendar."]])
    expect([sent, routine[:runs_without_school]]).to eq([[], false])
  end

  it "finishes Getting started for the parent who updates, but not when Google refuses" do
    finished = [["08:00", true, false], ["09:00", true, true], ["10:00", false, false]].map do |time, htmx, refused|
      repo.update_routine_fields(fp, { reminder_time: time })
      rows
      mocks[:store].dig("#{deps[:config].firestore_prefix}settings", "family").delete(:guide_finished_by)
      if refused
        allow(mocks[:sync_service]).to receive(:sync_routine).and_raise(SchoolBell::Calendar::SyncError, "boom")
      else
        allow(mocks[:sync_service]).to receive(:sync_routine).and_return(sync_status: "updated", cal_event_id: "cal-1")
      end
      press("/routines/out_of_date/#{fp}", form, htmx: htmx)
      repo.family_settings.guide_finished?("sub-parent-1")
    end

    expect(finished).to eq([true, false, true])
  end

  it "still saves and sends a tick when the other parent has updated the routine meanwhile" do
    day_off("2027-03-01")
    rows
    ticked = form(box: true)
    press("/routines/#{fp}/sync")

    expect(update(ticked).first).to eq("true")
    expect([sent, routine[:runs_without_school]]).to eq([[["2027-03-01"], []], true])
  end

  it "leaves alone a routine that has since been skipped, deleted from Google or moved back to review" do
    day_off("2027-03-01")
    rows
    opened = form
    kept = [{ status: "skipped" }, { sync_status: "detached" }, { status: "pending" }].map do |change|
      repo.update_routine_sync(fp, status: "synced", sync_status: "synced")
      repo.update_routine_sync(fp, **change)
      update(opened)
    end

    expect(kept.uniq).to eq([["false", "This routine has changed. Check it on the Routines page."]])
    expect(sent).to eq([])
  end

  it "updates one saved without a copy even when it has nothing to change" do
    mocks[:store].each_value { |docs| docs[fp]&.delete(:calendar_copy) }
    expect(routine[:calendar_copy]).to be_nil
    day_off("2027-03-01")
    rows
    expect(update(form(box: true)).first).to eq("true")
    expect(sent).to eq([[]])
    repo.update_routine_fields(fp, { reminder_time: "09:00" })
    expect(rows).to eq("Library" => ["New time: 9:00 AM"])
  end

  it "stays out of date when Google refuses or the sign-in has expired" do
    day_off("2027-03-01")
    rows
    failures = {
      502 => SchoolBell::Calendar::SyncError.new("down"), 401 => SchoolBell::Auth::InvalidGrantError.new("expired"),
      422 => SchoolBell::Calendar::NothingLeftError.new
    }.map do |status, error|
      allow(mocks[:sync_service]).to receive(:sync_routine).and_raise(error)
      press("/routines/out_of_date/#{fp}", form)
      [last_response.status == status, page.at_css("article .alert-danger") && page.at_css("article")["data-updated"]]
    end

    expect(failures).to eq([[true, "false"]] * 3)
    expect(rows.keys).to eq(["Library"])
  end

  it "can be tried again when Google refuses one whose tick leaves no days to skip", :aggregate_failures do
    mocks[:store].each_value { |docs| docs[fp]&.delete(:calendar_copy) }
    day_off("2027-03-01")
    rows
    refuse = true
    allow(mocks[:sync_service]).to receive(:sync_routine) do |payload|
      raise SchoolBell::Calendar::SyncError, "down" if refuse

      sent << payload[:skip_dates]
      { sync_status: "updated", cal_event_id: "cal-1" }
    end
    press("/routines/out_of_date/#{fp}", form(box: true))
    row = page.at_css("article")
    expect([row["data-updated"], row.at_css(".out-of-date-message"), row.at_css(".out-of-date-changes")])
      .to eq(["false", nil, nil])

    refuse = false
    expect(update(form)).to eq(["true", "Up to date in your calendar."])
    expect(sent).to eq([[]])
  end

  it "counts one that the family's words match, because routines in the calendar stay on the page" do
    day_off("2027-03-01")
    repo.save_hidden_words(["Library"], [])
    expect(rows.keys).to eq(["Library"])
    get "/routines"
    expect(page.at_css("#routine-#{fp} .badge").text).to eq("Calendar out of date")
  end

  describe "the mark on a card" do
    def badge = text(page.at_css(".badges .badge"))

    it "appears after an edit and goes after an update", :aggregate_failures do
      expect(rows).to eq({})
      press("/routines/#{fp}/edit", { "title" => "Library", "days_of_week" => ["MO"], "reminder_time" => "08:30",
                                      "changed" => "reminder_time" })
      expect(badge).to eq("Calendar out of date")
      get "/routines"
      expect(badge).to eq("Calendar out of date")
      press("/routines/#{fp}/sync")
      expect(badge).to eq("In Calendar")
    end

    it "is left out when the events can't be read after a save" do
      token = csrf
      allow(repo).to receive(:list_notices).and_raise("Firestore is down")
      post_with_csrf("/routines/#{fp}/restore", {}, csrf: token, htmx: true)

      expect([last_response.status, badge]).to eq([200, "In Calendar"])
    end
  end

  describe "the prompt" do
    def prompt = text(page.at_css("#calendar-prompt"))

    it "is on each page, and counts routines for other years too", :aggregate_failures do
      repo.save_children([{ name: "Mia", year_group: "Year 5" }])
      day_off("2027-03-01")
      %w[/events /routines /week /settings].each do |path|
        get path
        expect([path, prompt]).to eq([path, "1 routine in your calendar is out of date. Check and update"])
        expect(page.at_css("#calendar-prompt a")["href"]).to eq("/routines/out_of_date")
      end
    end

    it "comes with an event that counts as no school, or did", :aggregate_failures do
      day_off("2027-03-01")
      sent_with = {
        "skip" => {}, "restore" => {}, "edit" => { "title" => "Pupil Free Day", "start_date" => "2027-03-08" },
        "untick" => { "title" => "Pupil Free Day", "start_date" => "2027-03-08", "changed" => "no_school",
                      "no_school" => "0" }
      }.to_h do |action, params|
        press("/notices/#{"e" * 64}/#{action.sub("untick", "edit")}", params)
        expect(page.at_css("#calendar-prompt")["hx-swap-oob"]).to eq("true"), action
        [action, prompt]
      end

      expect(sent_with).to eq("skip" => "", "restore" => "1 routine in your calendar is out of date. Check and update",
                              "edit" => "1 routine in your calendar is out of date. Check and update",
                              "untick" => "")
      press("/notices/#{"e" * 64}/skip")
      expect(page.at_css("#calendar-prompt")).to be_nil
    end

    it "comes with a list when a button changes several events", :aggregate_failures do
      day_off("2027-03-01")
      id = "e" * 64
      # Added, then deleted by hand in Google Calendar, so that Undo covers it.
      repo.update_notice_sync(id, status: "approved", cal_event_id: "cal-9", sync_status: "detached")
      press("/notices/skip_selected", { "fingerprints" => id })
      expect([page.at_css("#calendar-prompt")&.[]("hx-swap-oob"), prompt]).to eq(["true", ""])
      skipped_at = repo.get_notice(id)[:updated_at].getutc.iso8601(6)
      press("/notices/restore_selected", { "fingerprints" => id, "skipped_at" => skipped_at })
      expect(prompt).to eq("1 routine in your calendar is out of date. Check and update")
      press("/notices/skip_remaining", { "shown" => id })
      expect([page.at_css("#calendar-prompt")&.[]("hx-swap-oob"), prompt]).to eq(["true", ""])
      press("/notices/#{id}/restore")
      press("/notices/#{id}/convert_to_routine")
      expect([page.at_css("#calendar-prompt")&.[]("hx-swap-oob"), prompt]).to eq(["true", ""])

      seed_notice("d" * 64, title: "Book Fair", start_date: "2027-03-01")
      press("/notices/skip_selected", { "fingerprints" => "d" * 64 })
      expect(page.at_css("#calendar-prompt")).to be_nil
    end

    it "is left out when the routines can't be read after a save" do
      day_off("2027-03-01")
      token = csrf
      allow(repo).to receive(:list_routines).and_raise("Firestore is down")
      post_with_csrf("/notices/#{"e" * 64}/skip", {}, csrf: token, htmx: true)

      expect([last_response.status, page.at_css("#calendar-prompt")]).to eq([200, nil])
    end
  end
end
