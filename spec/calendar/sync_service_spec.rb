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

    it "inserts a new all-day event built by EventBuilder" do
      event_data = {
        title: "Pupil Free Day",
        start_date: "2026-10-12",
        all_day: true,
        year_groups: ["K-6"],
        location: "School Campus",
        source_quote: "See https://evil.example.com/phish",
        page_number: 2
      }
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
      expect(captured_event.start.date).to eq("2026-10-12")
      expect(captured_event.end.date).to eq("2026-10-13")
      expect(captured_event.description).not_to include("https://evil.example.com")
    end

    it "inserts a new timed event with calendar timezone" do
      timed_event = {
        title: "P&C Meeting",
        start_date: "2026-09-22",
        start_time: "19:00",
        end_time: "20:30",
        all_day: false
      }
      expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
        expect(gcal_event.start.date_time).to eq("2026-09-22T19:00:00")
        expect(gcal_event.start.time_zone).to eq("Australia/Sydney")
        expect(gcal_event.end.date_time).to eq("2026-09-22T20:30:00")
        created_event
      end

      sync_service.sync_event(timed_event)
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

      it "wraps other ClientError status codes in SyncError" do
        error = Google::Apis::ClientError.new("Bad Request", status_code: 400)
        expect(calendar_service).to receive(:patch_event).and_raise(error)

        expect { sync_service.sync_event(existing_event) }.to raise_error(SchoolBell::Calendar::SyncError)
      end
    end

    it "wraps Google authorization/rate-limit API errors in SyncError on insert and patch" do
      [Google::Apis::RateLimitError, Google::Apis::AuthorizationError].each do |error_class|
        expect(calendar_service).to receive(:insert_event).and_raise(error_class.new("api error"))
        expect { sync_service.sync_event(title: "New", start_date: "2026-10-12", all_day: true) }
          .to raise_error(SchoolBell::Calendar::SyncError, /Calendar sync failed/)
      end

      existing = { cal_event_id: "gcal-existing-99", title: "Existing", start_date: "2026-08-21", all_day: true }
      expect(calendar_service).to receive(:patch_event)
        .and_raise(Google::Apis::RateLimitError.new("rate limited"))
      expect { sync_service.sync_event(existing) }
        .to raise_error(SchoolBell::Calendar::SyncError, /Calendar sync failed/)
    end

    it "requires explicit calendar_id, calendar_timezone, and service injection" do
      expect { described_class.new }.to raise_error(ArgumentError)
      expect { described_class.new(calendar_id: "primary", calendar_timezone: "Australia/Sydney") }
        .to raise_error(ArgumentError, /service/)
    end

    it "keeps backward-compatible constants" do
      expect(described_class::DETACHED_STATUS_CODES).to eq([404, 410])
      expect(described_class::DEFAULT_DURATION_SECONDS).to eq(3600)
      expect(described_class::URL_PATTERN).to eq(SchoolBell::Calendar::EventBuilder::URL_PATTERN)
    end
  end

  describe "#sync_routine" do
    let(:routine_data) do
      {
        title: "Sport Uniform",
        year_groups: ["Year 3"],
        days_of_week: %w[TU FR],
        start_date: "2026-05-04",
        reminder_time: "07:00"
      }
    end

    it "inserts a new recurring routine event built by RoutineBuilder" do
      created = Google::Apis::CalendarV3::Event.new(
        id: "gcal-rt-1",
        html_link: "https://calendar.google.com/event?eid=rt1"
      )
      expect(calendar_service).to receive(:insert_event) do |cal_id, gcal_event|
        expect(cal_id).to eq("shared-family@group.calendar.google.com")
        expect(gcal_event.summary).to eq("Sport Uniform (Year 3)")
        expect(gcal_event.recurrence).to eq(["RRULE:FREQ=WEEKLY;BYDAY=TU,FR"])
        created
      end

      result = sync_service.sync_routine(routine_data)
      expect(result).to eq(
        sync_status: "synced",
        cal_event_id: "gcal-rt-1",
        html_link: "https://calendar.google.com/event?eid=rt1"
      )
    end

    it "patches an existing routine event and returns detached on 404/410" do
      existing = routine_data.merge(cal_event_id: "gcal-rt-99")
      error = Google::Apis::ClientError.new("Not Found", status_code: 404)
      expect(calendar_service).to receive(:patch_event).with(
        "shared-family@group.calendar.google.com", "gcal-rt-99", anything
      ).and_raise(error)

      result = sync_service.sync_routine(existing)
      expect(result).to eq(sync_status: "detached", cal_event_id: "gcal-rt-99")
    end
  end
end
