# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/routine_builder"
require_relative "../../lib/no_school"
require_relative "../support/matching_children_examples"
require_relative "../support/children_fixtures"

RSpec.describe SchoolBell::Calendar::RoutineBuilder do
  include UrlScrubAssertions

  subject(:builder) { described_class.new(calendar_timezone: "Australia/Sydney") }
  let(:minimal_routine) { { title: "X", days_of_week: ["MO"], start_date: "2026-05-04" } }

  def sydney_clock(at)
    described_class.new(calendar_timezone: "Australia/Sydney", clock: -> { at })
  end

  it "builds a recurring calendar event snapped to the first matching weekday" do
    # 2026-05-04 is a Monday; days_of_week are TU, FR -> snaps to 2026-05-05 (Tuesday)
    event = builder.build(
      title: "Sport Uniform",
      year_groups: ["Year 3", "Year 4"],
      days_of_week: %w[TU FR],
      start_date: "2026-05-04",
      end_date: "2026-06-26",
      reminder_time: "07:00",
      effective_label: "Term 2",
      source_quote: "Wear sport uniform. See https://evil.example.com"
    )

    expect(event["summary"]).to eq("Sport Uniform (Year 3, Year 4)")
    expect(event["start"]).to include("date" => nil)
    expect(event["end"]).to include("date" => nil)
    expect(event["start"]["dateTime"]).to eq("2026-05-05T07:00:00")
    expect(event["start"]["timeZone"]).to eq("Australia/Sydney")
    expect(event["end"]["dateTime"]).to eq("2026-05-05T07:15:00")
    expect(event["end"]["timeZone"]).to eq("Australia/Sydney")
    expect(event["recurrence"]).to eq(["RRULE:FREQ=WEEKLY;BYDAY=TU,FR;UNTIL=20260626T135959Z"])
    expect(event["transparency"]).to eq("transparent")
    expect(event["colorId"]).to eq("2")
    expect(event["reminders"]["useDefault"]).to be(false)
    expect(event["reminders"]["overrides"]).to contain_exactly(
      { "method" => "popup", "minutes" => 0 },
      { "method" => "popup", "minutes" => 690 } # 19:30 prev day -> 07:00 = 11h30m = 690 min
    )
    expect(event["description"]).to include("Term 2")
    expect(event["description"]).to include("Wear sport uniform.")
    expect(event["description"]).not_to include("https://evil.example.com")
  end

  include_examples "matching children labelling",
                   lambda { |builder, attrs|
                     builder.build(
                       { title: "Library Day", days_of_week: ["WE"], start_date: "2026-05-06" }.merge(attrs)
                     )
                   },
                   "Library Day", "Library Day (Year 3, Year 5)", ""

  it "keeps effective_label and source lines alongside the For line" do
    event = builder.build(minimal_routine.merge(
                            title: "Library Day", matching_children: [TEST_CHILDREN[0]],
                            days_of_week: ["WE"], start_date: "2026-05-06",
                            effective_label: "Term 2", source_quote: "Bring library bag."
                          ))

    expect(event["description"]).to include("For: Mia (Year 3)")
    expect(event["description"]).to include("Term 2")
    expect(event["description"]).to include("Bring library bag.")
  end

  it "strips sanitizer-equivalent URL schemes from routine descriptions" do
    event = builder.build(
      title: "Library Day",
      days_of_week: ["WE"],
      start_date: "2026-05-06",
      source_quote: "Read at //cdn.example.org/book or mailto:library@example.org or data:text/plain,secret"
    )

    expect_no_urls(event["description"],
                   ["//cdn.example.org/book", "mailto:library@example.org", "data:text/plain"])
  end

  it "omits year groups from summary and UNTIL from RRULE when absent" do
    event = builder.build(
      title: "Library Bag",
      days_of_week: ["WE"],
      start_date: "2026-05-06" # already Wednesday
    )

    expect(event["summary"]).to eq("Library Bag")
    expect(event["start"]["dateTime"]).to eq("2026-05-06T07:00:00")
    expect(event["recurrence"]).to eq(["RRULE:FREQ=WEEKLY;BYDAY=WE"])
    # Always present (even when empty): on PATCH an omitted description
    # means "leave unchanged", while "" clears it (ADR-022).
    expect(event["description"]).to eq("")
  end

  it "defaults a blank or nil start_date to today in the calendar timezone, snapped to a selected weekday" do
    # 2026-05-03 15:00 UTC is Monday 2026-05-04 in Australia/Sydney.
    timed = sydney_clock(Time.utc(2026, 5, 3, 15, 0, 0))
    event = timed.build(minimal_routine.merge(days_of_week: ["FR"], start_date: nil))
    expect(event["start"]["dateTime"]).to eq("2026-05-08T07:00:00")

    blank_event = timed.build(minimal_routine.merge(start_date: ""))
    expect(blank_event["start"]["dateTime"]).to eq("2026-05-04T07:00:00")
  end

  it "keeps the earlier weeks of a routine without a start date when its calendar entry is updated" do
    # 2026-05-03 15:00 UTC is Monday 2026-05-04 in Australia/Sydney.
    linked = minimal_routine.merge(start_date: nil, end_date: "2026-06-22", cal_event_id: "cal-1",
                                   sync_status: "synced", created_at: Time.utc(2026, 5, 3, 15, 0, 0))
    last_week = sydney_clock(Time.utc(2026, 6, 23, 0, 0, 0))

    expect(last_week.build(linked)["start"]["dateTime"]).to eq("2026-05-04T07:00:00")
    expect { last_week.build(linked.merge(cal_event_id: nil)) }
      .to raise_error(SchoolBell::Calendar::InvalidEventError, /no dates before it ends/)
  end

  it "converts local end-of-day UNTIL in the calendar timezone to UTC (AEDT)" do
    event = builder.build(minimal_routine.merge(days_of_week: ["FR"], start_date: "2026-02-02", end_date: "2026-04-02"))
    expect(event["recurrence"]).to eq(["RRULE:FREQ=WEEKLY;BYDAY=FR;UNTIL=20260402T125959Z"])
  end

  it "raises InvalidEventError for an invalid calendar timezone with or without an explicit start_date" do
    # Invalid-zone builder stays inline: sydney_clock cannot express a bad zone.
    bad = described_class.new(calendar_timezone: "Not/AZone", clock: -> { Time.utc(2026, 5, 4) })
    expect { bad.build(minimal_routine.merge(start_date: nil)) }
      .to raise_error(SchoolBell::Calendar::InvalidEventError, /timezone/)
    expect { bad.build(minimal_routine.merge(end_date: "2026-06-01")) }
      .to raise_error(SchoolBell::Calendar::InvalidEventError, /timezone/)
  end

  it "refuses a routine it can't build" do
    rows = {
      "unreadable start date" => { start_date: "not-a-date" },
      "no days" => { days_of_week: [] },
      "only a weekend day" => { days_of_week: ["SU"] },
      "unreadable end date" => { end_date: "not-a-date" },
      # 2026-05-04 is a Monday, so the first Friday is after the end.
      "ends before its first day (#4)" => { days_of_week: ["FR"], end_date: "2026-05-04" },
      "impossible reminder time (#86)" => { reminder_time: "25:99" }
    }
    refusals = rows.transform_values do |attrs|
      builder.build(minimal_routine.merge(attrs))
      "built"
    rescue SchoolBell::Calendar::InvalidEventError => e
      e.message
    end

    expect(refusals).to match(
      "unreadable start date" => match(/start_date/),
      "no days" => match(/days_of_week/),
      "only a weekend day" => match(/days_of_week/),
      "unreadable end date" => match(/Routine end_date is invalid/),
      "ends before its first day (#4)" => "This routine has no dates before it ends. Edit its dates.",
      "impossible reminder time (#86)" => match(/time: 25:99/)
    )
  end

  it "reminds at the routine's time, and at its own evening time the day before" do
    minutes = {
      "earlier morning" => { reminder_time: "06:30" }, "later evening" => { evening_time: "20:15" },
      "noon" => { evening_time: "12:00" }, "last minute" => { evening_time: "23:59" },
      "blank evening" => { evening_time: "" }, "no evening" => { evening_time: "none" }
    }.transform_values do |attrs|
      builder.build(minimal_routine.merge(attrs))["reminders"]["overrides"].map { |popup| popup["minutes"] }
    end

    expect(minutes).to eq("earlier morning" => [0, 660], "later evening" => [0, 645], "noon" => [0, 1140],
                          "last minute" => [0, 421], "blank evening" => [0, 690], "no evening" => [0])
  end

  describe "every second week, or one weekday a month" do
    # 1 February 2027 is a Monday.
    let(:from) { { start_date: "2027-02-03", end_date: "2028-01-31" } }
    let(:patterns) do
      {
        "fortnightly" => { days_of_week: ["MO"], repeats: "fortnightly", fortnight_from: "2027-02-08" },
        "fortnightly, starting mid-week" => { days_of_week: %w[MO FR], repeats: "fortnightly",
                                              fortnight_from: "2027-02-01" },
        "first Tuesday" => { days_of_week: ["TU"], repeats: "monthly", month_week: 1 },
        "last Friday" => { days_of_week: ["FR"], repeats: "monthly", month_week: -1 }
      }
    end

    def build(**routine) = builder.build(minimal_routine.merge(from, routine))

    # Reads the rule as Google does: every second week is counted from the week of the
    # first date, with weeks starting on Monday.
    def google_dates(event)
      rule = event["recurrence"].first.delete_prefix("RRULE:").split(";").to_h { |part| part.split("=") }
      first = Date.iso8601(event["start"]["dateTime"][0, 10])
      codes = rule["BYDAY"].split(",")
      (first..Date.new(2028, 1, 31)).select do |date|
        next codes.intersect?(month_codes(date)) unless rule["INTERVAL"] == "2"

        codes.include?(day_code(date)) && (((date - first).to_i + first.cwday - 1) / 7).even?
      end
    end

    def day_code(date) = %w[SU MO TU WE TH FR SA][date.wday]

    # Such as 4FR and -1FR for a fourth Friday that is also the last.
    def month_codes(date)
      month = (Date.new(date.year, date.month, 1)..Date.new(date.year, date.month, -1))
      same_day = month.select { |day| day.wday == date.wday }
      [same_day.index(date) + 1, same_day.index(date) - same_day.size].map { |number| "#{number}#{day_code(date)}" }
    end

    it "gives Google the same dates as the rest of the app, from the first real one", :aggregate_failures do
      events = patterns.transform_values { |routine| build(**routine) }

      expect(events.transform_values { |event| [event["start"]["dateTime"][0, 10], event["recurrence"].first] }).to eq(
        "fortnightly" => ["2027-02-08", "RRULE:FREQ=WEEKLY;INTERVAL=2;WKST=MO;BYDAY=MO;UNTIL=20280131T125959Z"],
        "fortnightly, starting mid-week" =>
          ["2027-02-05", "RRULE:FREQ=WEEKLY;INTERVAL=2;WKST=MO;BYDAY=MO,FR;UNTIL=20280131T125959Z"],
        "first Tuesday" => ["2027-03-02", "RRULE:FREQ=MONTHLY;BYDAY=1TU;UNTIL=20280131T125959Z"],
        "last Friday" => ["2027-02-26", "RRULE:FREQ=MONTHLY;BYDAY=-1FR;UNTIL=20280131T125959Z"]
      )
      patterns.each do |name, routine|
        ours = SchoolBell::RoutineDays.new(routine).between(Date.new(2027, 2, 3), Date.new(2028, 1, 31))
        expect(google_dates(events[name])).to eq(ours), name
      end
    end

    it "refuses one with no date before its end, or with only days that have no school" do
      ends = { "2027-03-01" => [], "2027-03-31" => ["2027-03-02"] }.map do |end_date, skip_dates|
        build(**patterns["first Tuesday"], end_date: end_date, skip_dates: skip_dates)
      rescue SchoolBell::Calendar::InvalidEventError => e
        e.class
      end

      expect(ends).to eq([SchoolBell::Calendar::InvalidEventError, SchoolBell::Calendar::NothingLeftError])
    end

    it "refuses one whose week isn't settled, before it looks at the dates" do
      refusals = [{ repeats: "fortnightly" }, { repeats: "monthly", month_week: 1, days_of_week: %w[MO TU] }]
                 .map do |routine|
        build(**routine, start_date: "2027-03-01", end_date: "2027-02-01")
      rescue SchoolBell::Calendar::InvalidEventError => e
        [e.class, e.message]
      end

      expect(refusals).to eq(
        [[SchoolBell::Calendar::UnsettledError, "Choose which week this routine is on first."],
         [SchoolBell::Calendar::UnsettledError, "Edit this routine to choose one weekday and which week of the month."]]
      )
    end
  end

  it "builds when the snapped first occurrence equals end_date (#4 boundary)" do
    event = builder.build(minimal_routine.merge(days_of_week: ["FR"], end_date: "2026-05-08"))

    expect(event["start"]["dateTime"]).to eq("2026-05-08T07:00:00")
    expect(event["recurrence"]).to eq(["RRULE:FREQ=WEEKLY;BYDAY=FR;UNTIL=20260508T135959Z"])
  end

  it "raises InvalidEventError when a blank start defaults to today after a past end_date (#5)" do
    timed = sydney_clock(Time.utc(2026, 5, 3, 15, 0, 0))
    expect do
      timed.build(minimal_routine.merge(start_date: nil, end_date: "2026-05-01"))
    end.to raise_error(SchoolBell::Calendar::InvalidEventError, /no dates before it ends/)
  end

  describe "days with no school" do
    let(:routine) { minimal_routine.merge(end_date: "2026-05-18") }

    it "skips them on one line after the rule, at the routine's own time" do
      skipped = { skip_dates: %w[2026-05-04 2026-05-11] }
      seven, half_past_eight = [{}, { reminder_time: "08:30" }].map do |time|
        builder.build(routine.merge(skipped, time))
      end

      expect(seven["recurrence"]).to eq(["RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20260518T135959Z",
                                         "EXDATE;TZID=Australia/Sydney:20260504T070000,20260511T070000"])
      # The first day is skipped without moving the start.
      expect(seven["start"]["dateTime"]).to eq("2026-05-04T07:00:00")
      expect(half_past_eight["recurrence"].last).to end_with(":20260504T083000,20260511T083000")
      expect(builder.build(routine.merge(skip_dates: []))["recurrence"].size).to eq(1)
    end

    it "fits the longest list that Google takes" do
      dates = Array.new(SchoolBell::NoSchool::MAX_SKIPS) { |i| (Date.new(2027, 1, 1) + i).iso8601 }
      event = builder.build(routine.merge(days_of_week: %w[MO TU WE TH FR], end_date: "2030-12-20", skip_dates: dates))

      expect(event["recurrence"].join.length).to be_between(3950, 3999)
    end

    it "refuses a routine with no day left, but not one without an end" do
      all = %w[2026-05-04 2026-05-11 2026-05-18]

      expect { builder.build(routine.merge(skip_dates: all)) }
        .to raise_error(SchoolBell::Calendar::NothingLeftError, /no school/)
      expect(builder.build(minimal_routine.merge(skip_dates: all))).to include("recurrence")
    end
  end
end
