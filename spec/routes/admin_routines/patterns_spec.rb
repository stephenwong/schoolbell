# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../../support/fake_deps"

RSpec.describe "Fortnightly and monthly routines (BL-008)" do
  include_context "rack app with fake deps"

  let(:csrf_path) { "/routines" }
  let(:repo) { deps[:repo] }
  let(:fp) { "a" * 64 }
  # A Friday in the spring holidays. Term 4 starts on Monday 11 October.
  let(:today) { Date.new(2027, 10, 1) }
  let(:fortnightly) { { repeats: "fortnightly", fortnight_from: "2027-07-26" } }
  let(:unknown) { { repeats: "fortnightly", fortnight_from: nil } }

  before do
    allow(Date).to receive(:today).and_return(today)
    sign_in_via_callback(mocks[:oauth])
    repo.finish_guide("sub-parent-1")
    stub_refresh_access_token(mocks[:oauth])
  end

  # Saved afresh, because a second save would be merged into the first.
  def save(**fields)
    mocks[:store]["test_routines"]&.clear
    seed_routine(fp, title: "Library", days_of_week: ["MO"], year_groups: [], effective_label: nil,
                     start_date: "2027-10-11", end_date: "2027-12-17", **fields)
  end

  def routine = repo.get_routine(fp)
  def pattern(record = routine) = record.values_at(:repeats, :month_week, :fortnight_from)
  def page = Nokogiri::HTML(last_response.body)
  def text(node) = node&.text.to_s.gsub(/[[:space:]]+/, " ").strip
  def press(action, params = {}) = post_with_csrf("/routines/#{fp}/#{action}", params, csrf: csrf, htmx: true)

  # As the browser sends it: every field, and the names of the changed ones.
  def edit(fields, changed: fields.keys.join(","), leave_out: [])
    form = routine.slice(:title, :start_date, :end_date, :days_of_week, :repeats, :month_week).transform_keys(&:to_s)
    press("edit", { **form, **fields, "changed" => changed }.except(*leave_out).compact)
  end

  # What the card says about its week: its words, then its buttons.
  def week_on_card(card = page.at_css("#routine-#{fp}"))
    area = card.at_css(".routine-week")
    [text(area&.at_css("p, span")), area ? area.css("button").map { |button| text(button) } : []]
  end

  def shown_week
    get "/routines?all=1"
    week_on_card
  end

  def calendar_buttons = page.css("button").map { |button| text(button) }.grep(/(Add to|Update) Calendar/)

  # Presses a button the way htmx does, with the values that the page gave it.
  def choose(label, card = page)
    button = card.css(".routine-week button").find { |found| text(found) == label }
    post_with_csrf(button["hx-post"], JSON.parse(button["hx-vals"]), csrf: csrf, htmx: true)
  end

  describe "saving the form" do
    it "saves how often, and clears what belongs to another choice" do
      weekly = { repeats: "weekly" }
      monthly = { repeats: "monthly", month_week: 2 }
      rows = {
        "to fortnightly" => [weekly, { "repeats" => "fortnightly" }, ["fortnightly", nil, nil]],
        "to monthly" => [fortnightly, { "repeats" => "monthly", "month_week" => "-1" }, ["monthly", -1, nil]],
        "the week of the month" => [monthly, { "month_week" => "3" }, ["monthly", 3, nil]],
        "back to weekly" => [monthly, { "repeats" => "weekly" }, ["weekly", nil, nil]],
        "blank" => [monthly, { "repeats" => "" }, ["weekly", nil, nil]],
        "made up" => [monthly, { "repeats" => "daily" }, ["weekly", nil, nil]],
        "the same again" => [fortnightly, { "repeats" => "fortnightly" }, ["fortnightly", nil, "2027-07-26"]],
        "only the name" => [fortnightly, { "title" => "Books" }, ["fortnightly", nil, "2027-07-26"]]
      }
      seen = rows.transform_values do |(saved, changes, _)|
        save(month_week: nil, fortnight_from: nil, **saved)
        edit(changes)
        pattern
      end

      expect(seen).to eq(rows.transform_values(&:last))
    end

    it "leaves the pattern alone when an older page doesn't send it" do
      save(**fortnightly)
      edit({ "title" => "Books" }, changed: nil, leave_out: %w[repeats month_week])

      expect([routine[:title], *pattern]).to eq(["Books", "fortnightly", nil, "2027-07-26"])
    end

    it "ignores a week of the month that was chosen and then hidden again" do
      save(**fortnightly)
      # An old page, opened while it was weekly. Monthly and First were ticked, then Weekly again.
      edit({ "title" => "Books", "repeats" => "weekly", "month_week" => "1" }, changed: "title,month_week")

      expect([routine[:title], *pattern]).to eq(["Books", "fortnightly", nil, "2027-07-26"])
    end

    it "refuses a monthly routine without its week, or with two weekdays" do
      save
      answers = [{}, { "month_week" => "5" }, { "month_week" => "1", "days_of_week" => %w[MO TU] }].map do |fields|
        edit({ "repeats" => "monthly", **fields })
        [last_response.status, last_response.body]
      end

      week = "Choose which week of the month the routine is on"
      expect(answers).to eq([[422, week], [422, week], [422, "Choose only one weekday for a monthly routine"]])
      expect(pattern).to eq(["weekly", nil, nil])
    end

    it "takes the week of a fortnightly routine from a start date that a parent types" do
      # Its first Monday is the week after a start on Wednesday 20 October.
      rows = {
        "typed" => [fortnightly, { "start_date" => "2027-10-11" }, "2027-10-11"],
        "typed in the middle of the week" => [fortnightly, { "start_date" => "2027-10-20" }, "2027-10-25"],
        "with new days" => [fortnightly, { "start_date" => "2027-10-20", "days_of_week" => ["TH"] }, "2027-10-18"],
        "with the choice" => [{ repeats: "weekly" }, { "repeats" => "fortnightly", "start_date" => "2027-10-20" },
                              "2027-10-25"],
        "the same date" => [fortnightly, { "start_date" => "2027-10-12" }, "2027-07-26"],
        "removed" => [fortnightly, { "start_date" => "" }, "2027-07-26"],
        "only the end" => [fortnightly, { "end_date" => "2027-12-10" }, "2027-07-26"],
        "only the term" => [fortnightly, { "effective_label" => "Term 1 2028" }, "2027-07-26"],
        "monthly" => [{ repeats: "monthly", month_week: 1 }, { "start_date" => "2027-10-20" }, nil]
      }
      seen = rows.transform_values do |(saved, changes, _)|
        save(month_week: nil, fortnight_from: nil, start_date: "2027-10-12", **saved)
        edit(changes)
        routine[:fortnight_from]
      end

      expect(seen).to eq(rows.transform_values(&:last))
    end

    it "doesn't move the week from a page that is older than the saved start date" do
      save(**fortnightly)
      edit({ "start_date" => "2027-10-18", "end_date" => "2027-12-10" }, changed: "end_date")
      expect(pattern).to eq(["fortnightly", nil, "2027-07-26"])

      # A browser without the script sends no list, so only a different date counts.
      edit({ "start_date" => routine[:start_date] }, changed: nil)
      expect(pattern.last).to eq("2027-07-26")
      edit({ "start_date" => "2027-10-11" }, changed: nil)
      expect(pattern.last).to eq("2027-10-11")
    end

    it "adds one with its week from the typed start, and asks when only the term is known" do
      form = { "title" => "Chess", "days_of_week" => ["TU"], "repeats" => "fortnightly" }
      added = [{ "start_date" => "2027-10-13" }, { "effective_label" => "Term 4" }].map do |fields|
        earlier = repo.list_routines
        post_with_csrf("/routines", form.merge(fields), csrf: csrf)
        (repo.list_routines - earlier).first.values_at(:start_date, :fortnight_from)
      end

      expect(added).to eq([%w[2027-10-13 2027-10-18], ["2027-10-11", nil]])
    end
  end

  describe "the week on the card" do
    it "shows the next date and offers the other week", :aggregate_failures do
      rows = {
        {} => ["Next: Mon 18 Oct", ["Change to Mon 11 Oct"]],
        { start_date: "2027-07-26" } => ["Next: Mon 18 Oct", ["Change to Mon 11 Oct"]],
        { start_date: "2027-07-26", runs_without_school: true } => ["Next: Mon 4 Oct", ["Change to Mon 11 Oct"]],
        { end_date: "2027-10-17" } => ["", ["Change to Mon 11 Oct"]],
        { fortnight_from: "2027-10-11", end_date: "2027-10-17" } => ["Next: Mon 11 Oct", []],
        { end_date: "2028-04-07", start_date: "2028-01-01" } => ["Next: Mon 7 Feb 2028", ["Change to Mon 31 Jan 2028"]]
      }
      rows.each do |fields, expected|
        save(**fortnightly, **fields)
        expect(shown_week).to eq(expected), "#{fields}: #{week_on_card}"
        expect(calendar_buttons).to eq(["Add to Calendar"])
      end
      [{ repeats: "weekly" }, { repeats: "monthly", month_week: 1 },
       { **fortnightly, start_date: "2027-07-26", end_date: "2027-09-24" }].each do |fields|
        save(fortnight_from: nil, **fields)
        expect(shown_week).to eq(["", []])
        expect(page.css(".routine-week").size).to eq(0), "an empty group for #{fields}"
      end
    end

    it "asks when nobody has said, in place of the calendar button", :aggregate_failures do
      question = "Which week is it on? Choose its next date."
      [{}, { status: "synced", sync_status: "synced", cal_event_id: "c1" },
       { sync_status: "detached" }].each do |fields|
        save(**unknown, **fields)
        expect(shown_week).to eq([question, ["Mon 11 Oct", "Mon 18 Oct"]])
        expect(calendar_buttons).to eq([])
      end

      save(**unknown, end_date: "2027-10-17")
      expect(shown_week).to eq([question, ["Mon 11 Oct"]])
      save(**unknown, end_date: "2027-10-10", start_date: "2027-09-27")
      expect(shown_week).to eq(["It has no school days left before it ends. Edit its dates to choose a week.", []])
      save(repeats: "monthly", month_week: 1, days_of_week: %w[MO TU])
      expect(shown_week).to eq(["Edit this routine to choose one weekday and which week of the month.", []])
      expect(calendar_buttons).to eq([])
    end

    it "saves the week that is chosen, and changes it back" do
      save(**unknown)
      shown_week
      choose("Mon 18 Oct")
      expect(pattern.last).to eq("2027-10-18")
      expect(week_on_card(page)).to eq(["Next: Mon 18 Oct", ["Change to Mon 11 Oct"]])
      expect(calendar_buttons).to eq(["Add to Calendar"])

      choose("Change to Mon 11 Oct")
      expect(pattern.last).to eq("2027-10-11")
    end

    it "changes nothing from a page that showed another week, or none" do
      save(**unknown)
      shown_week
      asked = page
      choose("Mon 18 Oct")
      known = page
      # The other parent has answered since that page was opened.
      choose("Mon 11 Oct", asked)
      expect(pattern.last).to eq("2027-10-18")
      expect(week_on_card(page)).to eq(["Next: Mon 18 Oct", ["Change to Mon 11 Oct"]])

      choose("Change to Mon 11 Oct", known)
      choose("Change to Mon 11 Oct", known)
      expect(pattern.last).to eq("2027-10-11")

      repo.update_routine_fields(fp, { repeats: "weekly", fortnight_from: nil })
      choose("Mon 18 Oct", asked)
      expect(pattern).to eq(["weekly", nil, nil])
    end

    it "takes any day of the week, and refuses what isn't a date" do
      save(**unknown)
      press("week", { "date" => "2027-10-14", "shown" => "" })
      expect(pattern.last).to eq("2027-10-11")

      press("week", { "date" => "soon", "shown" => "2027-10-11" })
      expect([last_response.status, pattern.last]).to eq([422, "2027-10-11"])
    end

    it "leaves the dates out when the days off can't be read, but never offers the calendar" do
      csrf # reads the page, which needs the days off
      answers = [fortnightly, unknown].map do |fields|
        save(**fields)
        allow(repo).to receive(:list_notices).and_raise("down")
        edit({ "title" => "Books" })
        [last_response.status, week_on_card(page), calendar_buttons]
      end

      expect(answers).to eq(
        [[200, ["", []], ["Add to Calendar"]], [200, ["Refresh the page to choose which week it is on.", []], []]]
      )
    end
  end

  it "says how often on the card and in Settings" do
    save(**fortnightly, days_of_week: %w[MO TH])
    get "/routines?all=1"
    expect([text(page.at_css(".date-month")), text(page.at_css(".meta-time"))])
      .to eq(["2 WKS", "Every second Mon, Thu · 7:00 AM"])

    save(repeats: "monthly", month_week: -1, days_of_week: ["FR"], fortnight_from: nil)
    get "/routines?all=1"
    expect([text(page.at_css(".date-month")), text(page.at_css(".meta-time"))])
      .to eq(["LAST", "Last Fri of the month · 7:00 AM"])

    repo.save_hidden_words(["Library"], [])
    get "/settings"
    expect(text(page.at_css("#hidden-now"))).to include("Library Last Fri of the month · Hidden by")
  end

  describe "in Google Calendar" do
    let(:sent_rules) { [] }

    before do
      builder = SchoolBell::Calendar::RoutineBuilder.new(calendar_timezone: "Australia/Sydney")
      allow(mocks[:sync_service]).to receive(:sync_routine) do |payload|
        sent_rules << builder.build(payload)["recurrence"].first[/\ARRULE:(.*);UNTIL/, 1]
        { sync_status: "synced", cal_event_id: "cal-1" }
      end
    end

    it "is up to date once it has been sent" do
      seen = [fortnightly, { repeats: "monthly", month_week: 1, fortnight_from: nil }].map do |fields|
        save(**fields)
        press("sync")
        get "/routines/out_of_date"
        [routine[:status], page.css(".out-of-date-row").size]
      end

      expect(seen).to eq([["synced", 0], ["synced", 0]])
      expect(sent_rules).to eq(["FREQ=WEEKLY;INTERVAL=2;WKST=MO;BYDAY=MO", "FREQ=MONTHLY;BYDAY=1MO"])
    end

    it "is never sent before its week is known, even from an old page" do
      save(**unknown)
      press("sync")

      expect([last_response.status, text(page.at_css(".alert-danger"))])
        .to eq([422, "Choose which week this routine is on first."])
      expect([sent_rules, routine[:status], calendar_buttons]).to eq([[], "pending", []])
    end

    it "asks on the update page too, in place of a button", :aggregate_failures do
      save
      press("sync")
      get "/routines/out_of_date"
      seed_routine("b" * 64, title: "Band", days_of_week: ["TU"], status: "synced", sync_status: "synced",
                             cal_event_id: "c2", start_date: "2027-10-11", end_date: "2027-12-17", evening_time: "none")
      repo.update_routine_fields(fp, { reminder_time: "08:00" })
      get "/routines/out_of_date"
      version = page.at_css("#routine-#{fp} [name=version]")["value"]
      repo.update_routine_fields(fp, { repeats: "fortnightly", reminder_time: "07:00" })
      sent_rules.clear

      check_row = lambda do
        row = page.at_css("#routine-#{fp}")
        expect(row.css("button, form").size).to eq(0)
        expect(row["data-updated"]).to eq("false")
        expect(text(row.at_css(".out-of-date-message"))).to eq("Choose which week this routine is on first.")
        expect(row.css(".out-of-date-changes li").map { |change| text(change) }).to eq(["Now every second Mon"])
        expect(row.at_css("a.btn")["href"]).to eq("/routines?all=1#routine-#{fp}")
        expect(row.css(".alert-danger").size).to eq(0)
      end
      get "/routines/out_of_date"
      check_row.call
      expect(text(page.at_css("[data-update-all]"))).to eq("Update all 1")

      # A button on a page from before the change.
      post_with_csrf("/routines/out_of_date/#{fp}", { "version" => version, "changed" => "" }, csrf: csrf, htmx: true)
      check_row.call
      expect(sent_rules).to eq([])

      repo.update_routine_fields("b" * 64, { evening_time: "19:30" })
      get "/routines/out_of_date"
      expect(page.at_css("[data-update-all]")).to be_nil
    end
  end
end
