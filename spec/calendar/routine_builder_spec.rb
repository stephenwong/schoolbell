# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/routine_builder"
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

  it "raises InvalidEventError when start_date is malformed" do
    expect { builder.build(minimal_routine.merge(start_date: "not-a-date")) }
      .to raise_error(SchoolBell::Calendar::InvalidEventError)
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
      .to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/)
  end

  it "clears an all-day date, in case a parent changed the series in Google Calendar" do
    event = builder.build(minimal_routine)

    expect(event["start"]).to include("date" => nil)
    expect(event["end"]).to include("date" => nil)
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

  it "raises InvalidEventError when days_of_week is empty or invalid" do
    expect { builder.build(minimal_routine.merge(days_of_week: [])) }
      .to raise_error(SchoolBell::Calendar::InvalidEventError)
    expect { builder.build(minimal_routine.merge(days_of_week: ["SU"])) }
      .to raise_error(SchoolBell::Calendar::InvalidEventError)
  end

  it "raises InvalidEventError when end_date is malformed" do
    expect do
      builder.build(minimal_routine.merge(end_date: "not-a-date"))
    end.to raise_error(SchoolBell::Calendar::InvalidEventError, /Routine end_date is invalid/)
  end

  it "computes reminder offsets from a non-default reminder_time" do
    event = builder.build(minimal_routine.merge(reminder_time: "06:30"))

    expect(event["reminders"]["overrides"].map { |o| o["minutes"] }).to contain_exactly(0, 660)
  end

  it "raises InvalidEventError when the snapped first occurrence falls after end_date (#4)" do
    # 2026-05-04 is a Monday; FR-only snaps to Friday 2026-05-08, after the Monday end.
    expect do
      builder.build(minimal_routine.merge(days_of_week: ["FR"], end_date: "2026-05-04"))
    end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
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
    end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
  end

  it "raises InvalidEventError for a garbage reminder_time (#86)" do
    expect do
      builder.build(minimal_routine.merge(reminder_time: "25:99"))
    end.to raise_error(SchoolBell::Calendar::InvalidEventError)
  end
end
