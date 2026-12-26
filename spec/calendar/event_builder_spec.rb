# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/event_builder"
require_relative "../support/matching_children_examples"

RSpec.describe SchoolBell::Calendar::EventBuilder do
  include UrlScrubAssertions

  let(:builder) { described_class.new(calendar_timezone: "Australia/Sydney") }
  let(:minimal_event) { { title: "Event", start_date: "2026-09-04", all_day: true } }

  it "puts what to bring first, with the AI note on a used idea and nothing for an unused one" do
    events = { stated: { prep_notes: "Wear  orange" }, used: { prep_idea: "Towel", prep_idea_used: true },
               unused: { prep_idea: "Towel" } }
    first_lines = events.transform_values do |prep|
      builder.build(minimal_event.merge(year_groups: ["Year 2"], **prep))["description"].lines.first.chomp
    end

    expect(first_lines).to eq(
      stated: "Bring / wear: Wear orange", used: "Bring / wear (AI-generated, not from the newsletter): Towel",
      unused: "Year Groups: Year 2"
    )
  end

  describe "#build" do
    context "with an all-day event" do
      let(:event_data) do
        {
          title: "Pupil Free Day",
          start_date: "2026-10-12",
          end_date: nil,
          all_day: true,
          year_groups: ["K-6"],
          location: "School Campus",
          action_required: false,
          source_quote: "Monday 12 October is a Pupil Free Day. See https://evil.example.com/phish",
          page_number: 2
        }
      end

      it "builds an Event with exclusive end.date and sanitized description" do
        gcal_event = builder.build(event_data)

        expect(gcal_event).to be_a(Hash)
        expect(gcal_event["summary"]).to eq("Pupil Free Day")
        expect(gcal_event["location"]).to eq("School Campus")
        expect(gcal_event).not_to have_key("attendees")
        expect(gcal_event["start"]["date"]).to eq("2026-10-12")
        expect(gcal_event["start"]["dateTime"]).to be_nil
        expect(gcal_event["end"]["date"]).to eq("2026-10-13")
        expect(gcal_event["description"]).to include("Year Groups: K-6")
        expect(gcal_event["description"]).to include("Page 2")
        expect(gcal_event["description"]).not_to include("https://evil.example.com")
      end
    end

    it "strips sanitizer-equivalent URL schemes from descriptions" do
      data = {
        title: "Safety Notice",
        start_date: "2026-10-12",
        all_day: true,
        source_quote: "See ftp://files.example.org/x and //cdn.example.org/a and javascript:alert(1) " \
                      "or vbscript:msgbox or data:text/plain,secret or mailto:office@example.org"
      }

      description = builder.build(data)["description"]

      expect_no_urls(description, %w[ftp://files.example.org //cdn.example.org/a javascript:alert vbscript:msgbox
                                     data:text/plain mailto:office])
    end

    context "with a timed event" do
      let(:timed_event) do
        {
          title: "P&C Meeting",
          start_date: "2026-09-22",
          start_time: "19:00",
          end_time: "20:30",
          all_day: false,
          year_groups: ["All Parents"],
          location: "School Library",
          action_required: true,
          deadline: "2026-09-20",
          source_quote: "RSVP via www.example.org by 20 Sept.",
          page_number: 4
        }
      end

      it "sets date_time and calendar time_zone with action_required and deadline" do
        gcal_event = builder.build(timed_event)

        expect(gcal_event["start"]["dateTime"]).to eq("2026-09-22T19:00:00")
        expect(gcal_event["start"]["timeZone"]).to eq("Australia/Sydney")
        expect(gcal_event["end"]["dateTime"]).to eq("2026-09-22T20:30:00")
        expect(gcal_event["end"]["timeZone"]).to eq("Australia/Sydney")
        expect(gcal_event["description"]).to include("Action Required: Yes (Deadline: 2026-09-20)")
        expect(gcal_event["description"]).not_to include("www.example.org")
      end
    end

    context "with minimal description fields and string keys" do
      it "handles action_required without deadline and page_number without source_quote" do
        minimal = {
          "title" => "Assembly",
          "start_date" => "2026-09-04",
          "all_day" => true,
          "action_required" => true,
          "page_number" => 1
        }
        gcal_event = builder.build(minimal)

        expect(gcal_event["description"]).to include("Action Required: Yes")
        expect(gcal_event["description"]).to include("Source: Page 1")
      end

      it "gives the due date of an event that needs no action" do
        event = { title: "Photo orders", start_date: "2026-09-22", deadline: "2026-09-20" }

        expect(builder.build(event)["description"]).to eq("Deadline: 2026-09-20")
        expect(builder.build(event.merge(action_required: false))["description"]).to eq("Deadline: 2026-09-20")
      end

      it "formats source_quote without page_number" do
        quote_only = {
          title: "Mufti Day",
          start_date: "2026-09-11",
          all_day: true,
          source_quote: "Gold coin donation for Stewart House."
        }
        gcal_event = builder.build(quote_only)

        expect(gcal_event["description"]).to eq('Source: "Gold coin donation for Stewart House."')
      end
    end

    context "with matching_children" do
      include_examples "matching children labelling",
                       lambda { |builder, attrs|
                         builder.build({ title: "Assembly", start_date: "2026-09-04", all_day: true }.merge(attrs))
                       },
                       "Assembly", "Assembly", "Year Groups: Year 3, Year 5"
    end

    it "gives an all-day event the day after its last as the exclusive end" do
      rows = {
        "several days" => { start_date: "2026-10-12", end_date: "2026-10-14" },
        "one day, ending the day it starts (#7)" => { start_date: "2026-10-12", end_date: "2026-10-12" },
        "dates in an older format (#78)" => { start_date: "Oct 12 2026", end_date: "Oct 14 2026" },
        "not all day, but with no time" => { start_date: "2026-09-22", all_day: false }
      }
      results = rows.transform_values do |attrs|
        event = builder.build(minimal_event.merge(attrs))
        [event.dig("start", "date"), event.dig("end", "date"), event.dig("start", "dateTime")]
      end

      expect(results).to eq(
        "several days" => ["2026-10-12", "2026-10-15", nil],
        "one day, ending the day it starts (#7)" => ["2026-10-12", "2026-10-13", nil],
        "dates in an older format (#78)" => ["2026-10-12", "2026-10-15", nil],
        "not all day, but with no time" => ["2026-09-22", "2026-09-23", nil]
      )
    end

    it "works out when a timed event ends" do
      midnight = { start_time: "19:00", end_time: "00:00" }
      rows = {
        "no end time, running past midnight" => { start_time: "23:30" },
        "ends at midnight" => midnight,
        "ends at midnight, same end date" => midnight.merge(end_date: "2026-09-22"),
        "ends at midnight, next end date" => midnight.merge(end_date: "2026-09-23"),
        "ends before it starts" => { start_time: "14:30", end_time: "14:00" },
        "ends as it starts" => { start_time: "14:30", end_time: "14:30" },
        "ends at an earlier time on a later day" => { end_date: "2026-09-23", start_time: "14:30", end_time: "12:00" },
        "later end date, no end time (#8)" => { end_date: "2026-09-23", start_time: "09:00" },
        "dates in an older format (#78)" => { start_date: "Oct 12 2026", end_date: "Oct 13 2026",
                                              start_time: "19:00", end_time: "20:00" }
      }
      results = rows.transform_values do |attrs|
        event = builder.build(minimal_event.merge(start_date: "2026-09-22", all_day: false).merge(attrs))
        [event.dig("start", "dateTime"), event.dig("end", "dateTime")]
      end

      expect(results).to eq(
        "no end time, running past midnight" => %w[2026-09-22T23:30:00 2026-09-23T00:30:00],
        "ends at midnight" => %w[2026-09-22T19:00:00 2026-09-23T00:00:00],
        "ends at midnight, same end date" => %w[2026-09-22T19:00:00 2026-09-23T00:00:00],
        "ends at midnight, next end date" => %w[2026-09-22T19:00:00 2026-09-23T00:00:00],
        "ends before it starts" => %w[2026-09-22T14:30:00 2026-09-22T15:30:00],
        "ends as it starts" => %w[2026-09-22T14:30:00 2026-09-22T15:30:00],
        "ends at an earlier time on a later day" => %w[2026-09-22T14:30:00 2026-09-23T12:00:00],
        "later end date, no end time (#8)" => %w[2026-09-22T09:00:00 2026-09-23T10:00:00],
        "dates in an older format (#78)" => %w[2026-10-12T19:00:00 2026-10-13T20:00:00]
      )
    end

    it "refuses dates and times it can't use" do
      timed = { start_date: "2026-09-22", start_time: "19:00", end_time: "20:00", all_day: false }
      rows = {
        "no start date" => { start_date: nil },
        "unreadable start date" => { start_date: "not-a-date" },
        "unreadable end date" => { end_date: "not-a-date" },
        "ends before it starts (#7)" => { start_date: "2026-10-12", end_date: "2026-10-10" },
        "timed, ends before it starts (#7)" => timed.merge(end_date: "2026-09-21"),
        "timed, unreadable end date (#85)" => timed.merge(end_date: "not-a-date"),
        "no end time, unreadable end date (#85)" => timed.merge(end_date: "not-a-date", end_time: nil),
        "impossible start time (#86)" => timed.merge(start_time: "25:99", end_time: nil),
        "unreadable end time (#86)" => timed.merge(end_time: "abc"),
        "no room for the day after (#51)" => { start_date: "9999-12-31" }
      }
      refusals = rows.transform_values do |attrs|
        builder.build(minimal_event.merge(attrs))
        "built"
      rescue SchoolBell::Calendar::InvalidEventError => e
        e.message
      end

      expect(refusals).to match(
        "no start date" => match(/no date/i),
        "unreadable start date" => match(/start_date/i),
        "unreadable end date" => match(/end_date/i),
        "ends before it starts (#7)" => match(/end_date/i),
        "timed, ends before it starts (#7)" => match(/end_date/i),
        "timed, unreadable end date (#85)" => match(/end_date/i),
        "no end time, unreadable end date (#85)" => match(/end_date/i),
        "impossible start time (#86)" => match(/time: 25:99/),
        "unreadable end time (#86)" => match(/time: abc/),
        "no room for the day after (#51)" => match(/end_date/i)
      )
    end

    it "strips bare domains from location (#87)" do
      gcal_event = builder.build(minimal_event.merge(location: "Hall evil.test/phish"))

      expect(gcal_event["location"]).to eq("Hall")
    end

    it "leaves location nil when the raw location is only a URL" do
      gcal_event = builder.build(minimal_event.merge(location: "https://evil.example.com/phish"))

      expect(gcal_event["location"]).to be_nil
    end

    it "sends an empty location and description, so that a PATCH clears them" do
      expect(builder.build(minimal_event)).to include("location" => nil, "description" => "")
    end

    it "clears the other kind of time, so an event can switch between all day and timed" do
      all_day = builder.build(title: "Carnival", start_date: "2026-10-12", start_time: "09:00", all_day: true)
      timed = builder.build(title: "Carnival", start_date: "2026-10-12", start_time: "09:00")

      expect(all_day.values_at("start", "end")).to all(include("dateTime" => nil, "timeZone" => nil))
      expect(timed.values_at("start", "end")).to all(include("date" => nil))
    end
  end
end
