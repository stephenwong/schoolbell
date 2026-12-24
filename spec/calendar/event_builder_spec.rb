# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/event_builder"
require_relative "../support/matching_children_examples"

RSpec.describe SchoolBell::Calendar::EventBuilder do
  include UrlScrubAssertions

  let(:builder) { described_class.new(calendar_timezone: "Australia/Sydney") }
  let(:minimal_event) { { title: "Event", start_date: "2026-09-04", all_day: true } }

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

      it "computes exclusive end.date for multi-day all-day events" do
        multi_day = event_data.merge(start_date: "2026-10-12", end_date: "2026-10-14")
        gcal_event = builder.build(multi_day)

        expect(gcal_event["start"]["date"]).to eq("2026-10-12")
        expect(gcal_event["end"]["date"]).to eq("2026-10-15")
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

      it "defaults end_time to start_time + 1 hour and handles midnight rollover safely" do
        late_event = timed_event.merge(start_time: "23:30", end_time: nil)
        gcal_event = builder.build(late_event)

        expect(gcal_event["start"]["dateTime"]).to eq("2026-09-22T23:30:00")
        expect(gcal_event["end"]["dateTime"]).to eq("2026-09-23T00:30:00")
      end

      it "ends an event that finishes at midnight at the start of the next day" do
        evening = timed_event.merge(start_time: "19:00", end_time: "00:00")

        expect(builder.build(evening)["end"]["dateTime"]).to eq("2026-09-23T00:00:00")
        expect(builder.build(evening.merge(end_date: "2026-09-22"))["end"]["dateTime"]).to eq("2026-09-23T00:00:00")
        expect(builder.build(evening.merge(end_date: "2026-09-23"))["end"]["dateTime"]).to eq("2026-09-23T00:00:00")
      end

      it "falls back to the 1-hour default when same-day end_time <= start_time, preserving multi-day end times" do
        inverted = timed_event.merge(start_time: "14:30", end_time: "14:00")
        gcal_inverted = builder.build(inverted)
        expect(gcal_inverted["start"]["dateTime"]).to eq("2026-09-22T14:30:00")
        expect(gcal_inverted["end"]["dateTime"]).to eq("2026-09-22T15:30:00")

        equal = timed_event.merge(start_time: "14:30", end_time: "14:30")
        expect(builder.build(equal)["end"]["dateTime"]).to eq("2026-09-22T15:30:00")

        multi_day = timed_event.merge(start_date: "2026-09-22", end_date: "2026-09-23",
                                      start_time: "14:30", end_time: "12:00")
        gcal_multi = builder.build(multi_day)
        expect(gcal_multi["start"]["dateTime"]).to eq("2026-09-22T14:30:00")
        expect(gcal_multi["end"]["dateTime"]).to eq("2026-09-23T12:00:00")
      end

      it "falls back to all-day semantics when all_day is false and start_time is nil" do
        missing_time = timed_event.merge(start_time: nil, end_time: nil, all_day: false)
        gcal_event = builder.build(missing_time)

        expect(gcal_event["start"]["date"]).to eq("2026-09-22")
        expect(gcal_event["end"]["date"]).to eq("2026-09-23")
        expect(gcal_event["start"]["dateTime"]).to be_nil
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

    context "with invalid or missing start_date" do
      it "raises InvalidEventError when start_date is missing" do
        expect { builder.build(minimal_event.except(:start_date)) }
          .to raise_error(SchoolBell::Calendar::InvalidEventError, /no date/i)
      end

      it "raises InvalidEventError when start_date is unparseable" do
        expect { builder.build(minimal_event.merge(start_date: "not-a-date")) }
          .to raise_error(SchoolBell::Calendar::InvalidEventError, /start_date/i)
      end

      it "raises InvalidEventError when end_date is unparseable on all-day event" do
        expect { builder.build(minimal_event.merge(start_date: "2026-10-12", end_date: "not-a-date")) }
          .to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "raises InvalidEventError when all-day end_date is before start_date (#7)" do
        expect do
          builder.build(minimal_event.merge(start_date: "2026-10-12", end_date: "2026-10-10"))
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "still builds a one-day all-day event when end_date equals start_date (#7)" do
        gcal_event = builder.build(minimal_event.merge(start_date: "2026-10-12", end_date: "2026-10-12"))

        expect(gcal_event["start"]["date"]).to eq("2026-10-12")
        expect(gcal_event["end"]["date"]).to eq("2026-10-13")
      end

      it "raises InvalidEventError when timed end_date is before start_date (#7)" do
        expect do
          builder.build(minimal_event.merge(start_date: "2026-09-22", end_date: "2026-09-21",
                                            start_time: "19:00", end_time: "20:00", all_day: false))
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "raises InvalidEventError when timed end_date is unparseable (#85)" do
        expect do
          builder.build(minimal_event.merge(start_date: "2026-09-22", end_date: "not-a-date",
                                            start_time: "19:00", end_time: "20:00", all_day: false))
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
        expect do
          builder.build(minimal_event.merge(start_date: "2026-09-22", end_date: "not-a-date",
                                            start_time: "19:00", end_time: nil, all_day: false))
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "anchors the default timed end on end_date for multi-day events without end_time (#8)" do
        gcal_event = builder.build(minimal_event.merge(start_date: "2026-09-22", end_date: "2026-09-23",
                                                       start_time: "09:00", end_time: nil, all_day: false))

        expect(gcal_event["start"]["dateTime"]).to eq("2026-09-22T09:00:00")
        expect(gcal_event["end"]["dateTime"]).to eq("2026-09-23T10:00:00")
      end

      it "emits normalized ISO dates for leniently parsed all-day dates (#78)" do
        gcal_event = builder.build(minimal_event.merge(start_date: "Oct 12 2026", end_date: "Oct 14 2026"))

        expect(gcal_event["start"]["date"]).to eq("2026-10-12")
        expect(gcal_event["end"]["date"]).to eq("2026-10-15")
      end

      it "emits normalized ISO dates for leniently parsed timed dates (#78)" do
        gcal_event = builder.build(minimal_event.merge(start_date: "Oct 12 2026", end_date: "Oct 13 2026",
                                                       start_time: "19:00", end_time: "20:00", all_day: false))

        expect(gcal_event["start"]["dateTime"]).to eq("2026-10-12T19:00:00")
        expect(gcal_event["end"]["dateTime"]).to eq("2026-10-13T20:00:00")
      end

      it "raises InvalidEventError for garbage start_time and end_time (#86)" do
        expect do
          builder.build(minimal_event.merge(start_date: "2026-09-22", start_time: "25:99", all_day: false))
        end.to raise_error(SchoolBell::Calendar::InvalidEventError)
        expect do
          builder.build(minimal_event.merge(start_date: "2026-09-22", start_time: "19:00", end_time: "abc",
                                            all_day: false))
        end.to raise_error(SchoolBell::Calendar::InvalidEventError)
      end

      it "raises InvalidEventError when the all-day exclusive end would overflow year 9999 (#51 backstop)" do
        expect do
          builder.build(minimal_event.merge(start_date: "9999-12-31"))
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end
    end

    it "strips bare domains from location (#87)" do
      gcal_event = builder.build(minimal_event.merge(location: "Hall evil.test/phish"))

      expect(gcal_event["location"]).to eq("Hall")
    end

    it "leaves location nil when the raw location is only a URL" do
      gcal_event = builder.build(minimal_event.merge(location: "https://evil.example.com/phish"))

      expect(gcal_event["location"]).to be_nil
    end

    it "clears the other kind of time, so an event can switch between all day and timed" do
      all_day = builder.build(title: "Carnival", start_date: "2026-10-12", start_time: "09:00", all_day: true)
      timed = builder.build(title: "Carnival", start_date: "2026-10-12", start_time: "09:00")

      expect(all_day.values_at("start", "end")).to all(include("dateTime" => nil, "timeZone" => nil))
      expect(timed.values_at("start", "end")).to all(include("date" => nil))
    end

    it "always includes the location key (null clears on PATCH, omission would not)" do
      gcal_event = builder.build(minimal_event)

      expect(gcal_event).to have_key("location")
      expect(gcal_event["location"]).to be_nil
    end

    it "always includes the description key (empty string clears on PATCH, omission would not)" do
      gcal_event = builder.build(minimal_event)

      expect(gcal_event).to have_key("description")
      expect(gcal_event["description"]).to eq("")
    end
  end
end
