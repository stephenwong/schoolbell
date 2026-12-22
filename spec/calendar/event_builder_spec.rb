# frozen_string_literal: true

require "spec_helper"
require "google/apis/calendar_v3"
require_relative "../../lib/calendar/event_builder"

RSpec.describe SchoolBell::Calendar::EventBuilder do
  let(:builder) { described_class.new(calendar_timezone: "Australia/Sydney") }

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

        expect(gcal_event).to be_a(Google::Apis::CalendarV3::Event)
        expect(gcal_event.summary).to eq("Pupil Free Day")
        expect(gcal_event.location).to eq("School Campus")
        expect(gcal_event.attendees).to be_nil
        expect(gcal_event.start.date).to eq("2026-10-12")
        expect(gcal_event.start.date_time).to be_nil
        expect(gcal_event.end.date).to eq("2026-10-13")
        expect(gcal_event.description).to include("Year Groups: K-6")
        expect(gcal_event.description).to include("Page 2")
        expect(gcal_event.description).not_to include("https://evil.example.com")
      end

      it "computes exclusive end.date for multi-day all-day events" do
        multi_day = event_data.merge(start_date: "2026-10-12", end_date: "2026-10-14")
        gcal_event = builder.build(multi_day)

        expect(gcal_event.start.date).to eq("2026-10-12")
        expect(gcal_event.end.date).to eq("2026-10-15")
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

      description = builder.build(data).description

      %w[ftp://files.example.org //cdn.example.org/a javascript:alert vbscript:msgbox
         data:text/plain mailto:office].each do |fragment|
        expect(description).not_to include(fragment)
      end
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

        expect(gcal_event.start.date_time).to eq("2026-09-22T19:00:00")
        expect(gcal_event.start.time_zone).to eq("Australia/Sydney")
        expect(gcal_event.end.date_time).to eq("2026-09-22T20:30:00")
        expect(gcal_event.end.time_zone).to eq("Australia/Sydney")
        expect(gcal_event.description).to include("Action Required: Yes (Deadline: 2026-09-20)")
        expect(gcal_event.description).not_to include("www.example.org")
      end

      it "defaults end_time to start_time + 1 hour and handles midnight rollover safely" do
        late_event = timed_event.merge(start_time: "23:30", end_time: nil)
        gcal_event = builder.build(late_event)

        expect(gcal_event.start.date_time).to eq("2026-09-22T23:30:00")
        expect(gcal_event.end.date_time).to eq("2026-09-23T00:30:00")
      end

      it "falls back to the 1-hour default when same-day end_time <= start_time, preserving multi-day end times" do
        inverted = timed_event.merge(start_time: "14:30", end_time: "14:00")
        gcal_inverted = builder.build(inverted)
        expect(gcal_inverted.start.date_time).to eq("2026-09-22T14:30:00")
        expect(gcal_inverted.end.date_time).to eq("2026-09-22T15:30:00")

        equal = timed_event.merge(start_time: "14:30", end_time: "14:30")
        expect(builder.build(equal).end.date_time).to eq("2026-09-22T15:30:00")

        multi_day = timed_event.merge(start_date: "2026-09-22", end_date: "2026-09-23",
                                      start_time: "14:30", end_time: "12:00")
        gcal_multi = builder.build(multi_day)
        expect(gcal_multi.start.date_time).to eq("2026-09-22T14:30:00")
        expect(gcal_multi.end.date_time).to eq("2026-09-23T12:00:00")
      end

      it "falls back to all-day semantics when all_day is false and start_time is nil" do
        missing_time = timed_event.merge(start_time: nil, end_time: nil, all_day: false)
        gcal_event = builder.build(missing_time)

        expect(gcal_event.start.date).to eq("2026-09-22")
        expect(gcal_event.end.date).to eq("2026-09-23")
        expect(gcal_event.start.date_time).to be_nil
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

        expect(gcal_event.description).to include("Action Required: Yes")
        expect(gcal_event.description).to include("Source: Page 1")
      end

      it "formats source_quote without page_number" do
        quote_only = {
          title: "Mufti Day",
          start_date: "2026-09-11",
          all_day: true,
          source_quote: "Gold coin donation for Stewart House."
        }
        gcal_event = builder.build(quote_only)

        expect(gcal_event.description).to eq('Source: "Gold coin donation for Stewart House."')
      end
    end

    context "with matching_children" do
      let(:assembly) do
        {
          title: "Assembly",
          start_date: "2026-09-04",
          all_day: true,
          year_groups: ["Year 3", "Year 5"],
          matching_children: [
            { name: "Mia", year_group: "Year 3" },
            { name: "Jack", year_group: "Year 5" }
          ]
        }
      end

      it "suffixes the summary with child names and uses a For line in the description" do
        gcal_event = builder.build(assembly)

        expect(gcal_event.summary).to eq("Assembly (Mia, Jack)")
        expect(gcal_event.description).to include("For: Mia (Year 3), Jack (Year 5)")
        expect(gcal_event.description).not_to include("Year Groups:")
      end

      it "accepts string-keyed records and children" do
        data = assembly.transform_keys(&:to_s).merge(
          "matching_children" => [{ "name" => "Mia", "year_group" => "Year 3" }]
        )
        gcal_event = builder.build(data)

        expect(gcal_event.summary).to eq("Assembly (Mia)")
        expect(gcal_event.description).to include("For: Mia (Year 3)")
      end

      it "omits the year group from the For line when a matching child has none" do
        gcal_event = builder.build(assembly.merge(matching_children: [{ name: "Mia" }]))

        expect(gcal_event.summary).to eq("Assembly (Mia)")
        expect(gcal_event.description).to eq("For: Mia")
      end

      it "falls back to year-only output when matching_children is absent, empty, or malformed" do
        [nil, [], ["Mia"], [{ name: "", year_group: "Year 3" }], [{ year_group: "Year 3" }]].each do |bad|
          gcal_event = builder.build(assembly.merge(matching_children: bad))

          expect(gcal_event.summary).to eq("Assembly")
          expect(gcal_event.description).to include("Year Groups: Year 3, Year 5")
        end
      end

      it "strips URLs from child names" do
        data = assembly.merge(
          matching_children: [{ name: "Mia https://evil.example.com", year_group: "Year 3" }]
        )
        gcal_event = builder.build(data)

        expect(gcal_event.summary).to eq("Assembly (Mia)")
        expect(gcal_event.summary).not_to include("evil.example.com")
      end
    end

    context "with invalid or missing start_date" do
      it "raises InvalidEventError when start_date is missing" do
        expect { builder.build(title: "No Date", all_day: true) }
          .to raise_error(SchoolBell::Calendar::InvalidEventError, /start_date/i)
      end

      it "raises InvalidEventError when start_date is unparseable" do
        expect { builder.build(title: "Bad Date", start_date: "not-a-date", all_day: true) }
          .to raise_error(SchoolBell::Calendar::InvalidEventError, /start_date/i)
      end

      it "raises InvalidEventError when end_date is unparseable on all-day event" do
        expect { builder.build(title: "Bad End", start_date: "2026-10-12", end_date: "not-a-date", all_day: true) }
          .to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "raises InvalidEventError when all-day end_date is before start_date (#7)" do
        expect do
          builder.build(title: "Inverted", start_date: "2026-10-12", end_date: "2026-10-10", all_day: true)
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "still builds a one-day all-day event when end_date equals start_date (#7)" do
        gcal_event = builder.build(title: "One Day", start_date: "2026-10-12", end_date: "2026-10-12", all_day: true)

        expect(gcal_event.start.date).to eq("2026-10-12")
        expect(gcal_event.end.date).to eq("2026-10-13")
      end

      it "raises InvalidEventError when timed end_date is before start_date (#7)" do
        expect do
          builder.build(title: "Inverted", start_date: "2026-09-22", end_date: "2026-09-21",
                        start_time: "19:00", end_time: "20:00", all_day: false)
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "raises InvalidEventError when timed end_date is unparseable (#85)" do
        expect do
          builder.build(title: "Bad End", start_date: "2026-09-22", end_date: "not-a-date",
                        start_time: "19:00", end_time: "20:00", all_day: false)
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
        expect do
          builder.build(title: "Bad End", start_date: "2026-09-22", end_date: "not-a-date",
                        start_time: "19:00", end_time: nil, all_day: false)
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end

      it "anchors the default timed end on end_date for multi-day events without end_time (#8)" do
        gcal_event = builder.build(title: "Camp", start_date: "2026-09-22", end_date: "2026-09-23",
                                   start_time: "09:00", end_time: nil, all_day: false)

        expect(gcal_event.start.date_time).to eq("2026-09-22T09:00:00")
        expect(gcal_event.end.date_time).to eq("2026-09-23T10:00:00")
      end

      it "emits normalized ISO dates for leniently parsed all-day dates (#78)" do
        gcal_event = builder.build(title: "Legacy", start_date: "Oct 12 2026", end_date: "Oct 14 2026",
                                   all_day: true)

        expect(gcal_event.start.date).to eq("2026-10-12")
        expect(gcal_event.end.date).to eq("2026-10-15")
      end

      it "emits normalized ISO dates for leniently parsed timed dates (#78)" do
        gcal_event = builder.build(title: "Legacy", start_date: "Oct 12 2026", end_date: "Oct 13 2026",
                                   start_time: "19:00", end_time: "20:00", all_day: false)

        expect(gcal_event.start.date_time).to eq("2026-10-12T19:00:00")
        expect(gcal_event.end.date_time).to eq("2026-10-13T20:00:00")
      end

      it "raises InvalidEventError for garbage start_time and end_time (#86)" do
        expect do
          builder.build(title: "Bad Time", start_date: "2026-09-22", start_time: "25:99", all_day: false)
        end.to raise_error(SchoolBell::Calendar::InvalidEventError)
        expect do
          builder.build(title: "Bad Time", start_date: "2026-09-22", start_time: "19:00", end_time: "abc",
                        all_day: false)
        end.to raise_error(SchoolBell::Calendar::InvalidEventError)
      end

      it "raises InvalidEventError when the all-day exclusive end would overflow year 9999 (#51 backstop)" do
        expect do
          builder.build(title: "Far Future", start_date: "9999-12-31", all_day: true)
        end.to raise_error(SchoolBell::Calendar::InvalidEventError, /end_date/i)
      end
    end

    it "strips bare domains from location (#87)" do
      gcal_event = builder.build(title: "Assembly", start_date: "2026-09-04", all_day: true,
                                 location: "Hall evil.test/phish")

      expect(gcal_event.location).to eq("Hall")
    end

    it "leaves location nil when the raw location is only a URL" do
      gcal_event = builder.build(title: "Assembly", start_date: "2026-09-04", all_day: true,
                                 location: "https://evil.example.com/phish")

      expect(gcal_event.location).to be_nil
    end
  end
end
