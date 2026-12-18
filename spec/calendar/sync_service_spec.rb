# frozen_string_literal: true

require "spec_helper"
require "google/apis/calendar_v3"
require_relative "../../lib/calendar/sync_service"

RSpec.describe SchoolBell::Calendar::SyncService do
  let(:calendar_service) { instance_double(Google::Apis::CalendarV3::CalendarService) }
  let(:sync_service) do
    described_class.new(
      calendar_id: "shared-family@group.calendar.google.com",
      calendar_timezone: "Australia/Sydney",
      service: calendar_service
    )
  end

  describe "#sync_event" do
    let(:created_event) do
      Google::Apis::CalendarV3::Event.new(
        id: "gcal-evt-123",
        html_link: "https://calendar.google.com/event?eid=123"
      )
    end

    context "when syncing an all-day event" do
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

      it "inserts an event with exclusive end.date and sanitized description" do
        captured_event = nil
        expect(calendar_service).to receive(:insert_event) do |cal_id, gcal_event, **kwargs|
          expect(cal_id).to eq("shared-family@group.calendar.google.com")
          expect(kwargs).not_to have_key(:send_updates)
          captured_event = gcal_event
          created_event
        end

        result = sync_service.sync_event(event_data)

        expect(result).to eq(
          sync_status: "synced",
          cal_event_id: "gcal-evt-123",
          html_link: "https://calendar.google.com/event?eid=123"
        )
        expect(captured_event.summary).to eq("Pupil Free Day")
        expect(captured_event.location).to eq("School Campus")
        expect(captured_event.attendees).to be_nil
        expect(captured_event.start.date).to eq("2026-10-12")
        expect(captured_event.start.date_time).to be_nil
        expect(captured_event.end.date).to eq("2026-10-13")
        expect(captured_event.description).to include("Year Groups: K-6")
        expect(captured_event.description).to include("Page 2")
        expect(captured_event.description).not_to include("https://evil.example.com")
      end

      it "computes exclusive end.date for multi-day all-day events" do
        multi_day = event_data.merge(start_date: "2026-10-12", end_date: "2026-10-14")
        expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
          expect(gcal_event.start.date).to eq("2026-10-12")
          expect(gcal_event.end.date).to eq("2026-10-15")
          created_event
        end

        sync_service.sync_event(multi_day)
      end
    end

    context "when syncing a timed event" do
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

      it "sets date_time and Australia/Sydney time_zone with action_required and deadline" do
        expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
          expect(gcal_event.start.date_time).to eq("2026-09-22T19:00:00")
          expect(gcal_event.start.time_zone).to eq("Australia/Sydney")
          expect(gcal_event.end.date_time).to eq("2026-09-22T20:30:00")
          expect(gcal_event.end.time_zone).to eq("Australia/Sydney")
          expect(gcal_event.description).to include("Action Required: Yes (Deadline: 2026-09-20)")
          expect(gcal_event.description).not_to include("www.example.org")
          created_event
        end

        sync_service.sync_event(timed_event)
      end

      it "defaults end_time to start_time + 1 hour and handles midnight rollover safely" do
        late_event = timed_event.merge(start_time: "23:30", end_time: nil)
        expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
          expect(gcal_event.start.date_time).to eq("2026-09-22T23:30:00")
          expect(gcal_event.end.date_time).to eq("2026-09-23T00:30:00")
          created_event
        end

        sync_service.sync_event(late_event)
      end

      it "falls back to all-day semantics when all_day is false and start_time is nil" do
        missing_time = timed_event.merge(start_time: nil, end_time: nil, all_day: false)
        expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
          expect(gcal_event.start.date).to eq("2026-09-22")
          expect(gcal_event.end.date).to eq("2026-09-23")
          expect(gcal_event.start.date_time).to be_nil
          created_event
        end

        sync_service.sync_event(missing_time)
      end
    end

    context "when re-syncing an event with an existing cal_event_id" do
      let(:existing_event) do
        {
          cal_event_id: "gcal-existing-99",
          title: "Book Week Parade",
          start_date: "2026-08-21",
          all_day: true
        }
      end

      it "calls patch_event instead of insert_event" do
        updated = Google::Apis::CalendarV3::Event.new(
          id: "gcal-existing-99",
          html_link: "https://calendar.google.com/event?eid=99"
        )
        expect(calendar_service).to receive(:patch_event) do |cal_id, event_id, gcal_event, **kwargs|
          expect(cal_id).to eq("shared-family@group.calendar.google.com")
          expect(event_id).to eq("gcal-existing-99")
          expect(gcal_event.summary).to eq("Book Week Parade")
          expect(kwargs).not_to have_key(:send_updates)
          updated
        end

        result = sync_service.sync_event(existing_event)
        expect(result).to eq(
          sync_status: "updated",
          cal_event_id: "gcal-existing-99",
          html_link: "https://calendar.google.com/event?eid=99"
        )
      end

      it "returns detached status on 404 without auto-recreating" do
        error = Google::Apis::ClientError.new("Not Found", status_code: 404)
        expect(calendar_service).to receive(:patch_event).and_raise(error)
        expect(calendar_service).not_to receive(:insert_event)

        result = sync_service.sync_event(existing_event)
        expect(result).to eq(sync_status: "detached", cal_event_id: "gcal-existing-99")
      end

      it "returns detached status on 410 without auto-recreating" do
        error = Google::Apis::ClientError.new("Gone", status_code: 410)
        expect(calendar_service).to receive(:patch_event).and_raise(error)
        expect(calendar_service).not_to receive(:insert_event)

        result = sync_service.sync_event(existing_event)
        expect(result).to eq(sync_status: "detached", cal_event_id: "gcal-existing-99")
      end

      it "re-raises other ClientError status codes" do
        error = Google::Apis::ClientError.new("Bad Request", status_code: 400)
        expect(calendar_service).to receive(:patch_event).and_raise(error)

        expect { sync_service.sync_event(existing_event) }.to raise_error(Google::Apis::ClientError)
      end
    end

    context "when action_required has no deadline and no source_quote" do
      it "handles minimal description fields cleanly" do
        minimal = {
          "title" => "Assembly",
          "start_date" => "2026-09-04",
          "all_day" => true,
          "action_required" => true,
          "page_number" => 1
        }
        expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
          expect(gcal_event.description).to include("Action Required: Yes")
          expect(gcal_event.description).to include("Source: Page 1")
          created_event
        end

        sync_service.sync_event(minimal)
      end

      it "formats source_quote without page_number" do
        quote_only = {
          title: "Mufti Day",
          start_date: "2026-09-11",
          all_day: true,
          source_quote: "Gold coin donation for Stewart House."
        }
        expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
          expect(gcal_event.description).to eq('Source: "Gold coin donation for Stewart House."')
          created_event
        end

        sync_service.sync_event(quote_only)
      end
    end

    it "instantiates a default CalendarService when service is not injected" do
      expect { described_class.new }.not_to raise_error
    end
  end
end
