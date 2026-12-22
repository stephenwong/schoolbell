# frozen_string_literal: true

require "spec_helper"
require "digest"
require "google/apis/calendar_v3"
require_relative "../../lib/calendar/sync_service"

# Stateful stand-in honouring the CalendarService surface SyncService uses
# (insert/list/patch): client-supplied ids collide with 409, private
# extended-property list filtering works, and an insert can commit then
# raise (lost response) to exercise retry adoption.
class SyncServiceSpecFakeCalendar
  attr_reader :events, :insert_calls, :patch_calls

  def initialize
    @events = []
    @insert_calls = 0
    @patch_calls = 0
    @fail_next_insert_after_commit = false
  end

  def fail_next_insert_after_commit!
    @fail_next_insert_after_commit = true
  end

  def insert_event(_cal_id, gcal_event)
    @insert_calls += 1
    if gcal_event.id && @events.any? { |e| e.id == gcal_event.id }
      raise Google::Apis::ClientError.new("duplicate", status_code: 409)
    end

    stored = Google::Apis::CalendarV3::Event.new(
      id: gcal_event.id || "gcal-fake-#{@events.size + 1}",
      summary: gcal_event.summary,
      start: gcal_event.start,
      end: gcal_event.end,
      recurrence: gcal_event.recurrence,
      extended_properties: gcal_event.extended_properties,
      html_link: "https://calendar.google.com/event?eid=fake"
    )
    @events << stored
    if @fail_next_insert_after_commit
      @fail_next_insert_after_commit = false
      raise Google::Apis::TransmissionError, "response lost"
    end
    stored
  end

  def patch_event(_cal_id, event_id, gcal_event)
    @patch_calls += 1
    found = @events.find { |e| e.id == event_id }
    raise Google::Apis::ClientError.new("Not Found", status_code: 404) unless found

    found.summary = gcal_event.summary
    found
  end

  def list_events(_cal_id, **kwargs)
    items = @events.reject { |e| e.status == "cancelled" }
    property = kwargs[:private_extended_property]
    if property
      key, value = property.split("=", 2)
      items = items.select { |e| e.extended_properties&.private&.[](key) == value }
    end
    Google::Apis::CalendarV3::Events.new(items: items)
  end
end

RSpec.describe SchoolBell::Calendar::SyncService do
  let(:calendar_service) { instance_double(Google::Apis::CalendarV3::CalendarService) }
  let(:sync_service) do
    described_class.new(
      calendar_id: "shared-family@group.calendar.google.com",
      calendar_timezone: "Australia/Sydney",
      service: calendar_service
    )
  end

  before do
    allow(calendar_service).to receive(:list_events)
      .and_return(Google::Apis::CalendarV3::Events.new(items: []))
  end

  describe SchoolBell::Calendar::SyncError do
    it "defaults status_code to nil for plain construction" do
      error = SchoolBell::Calendar::SyncError.new("network timeout")
      expect(error.message).to eq("network timeout")
      expect(error.status_code).to be_nil
    end

    it "carries an explicit status_code keyword" do
      error = SchoolBell::Calendar::SyncError.new("Calendar sync failed: Google::Apis::ClientError",
                                                  status_code: 401)
      expect(error.message).to eq("Calendar sync failed: Google::Apis::ClientError")
      expect(error.status_code).to eq(401)
    end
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

      it "carries the Google status_code on SyncError from patch failures (finding #52)" do
        expect(calendar_service).to receive(:patch_event)
          .and_raise(Google::Apis::ClientError.new("Bad Request", status_code: 400))

        expect { sync_service.sync_event(existing_event) }.to raise_error(
          SchoolBell::Calendar::SyncError, "Calendar sync failed: Google::Apis::ClientError"
        ) { |error| expect(error.status_code).to eq(400) }
      end
    end

    it "carries Google status_code on SyncError from insert failures, message unchanged (finding #52)" do
      [401, 403].each do |code|
        expect(calendar_service).to receive(:insert_event)
          .and_raise(Google::Apis::ClientError.new("api error", status_code: code))

        expect { sync_service.sync_event(title: "New", start_date: "2026-10-12", all_day: true) }
          .to raise_error(SchoolBell::Calendar::SyncError,
                          "Calendar sync failed: Google::Apis::ClientError") do |error|
          expect(error.status_code).to eq(code)
        end
      end
    end

    it "leaves status_code nil when the Google error carries none (finding #52)" do
      expect(calendar_service).to receive(:insert_event)
        .and_raise(Google::Apis::RateLimitError.new("rate limited"))

      expect { sync_service.sync_event(title: "New", start_date: "2026-10-12", all_day: true) }
        .to raise_error(SchoolBell::Calendar::SyncError, /Calendar sync failed/) do |error|
        expect(error.status_code).to be_nil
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

  # Findings #19/#65: adopt-before-insert. SyncService stamps
  # extendedProperties.private {fingerprint, kind} + a deterministic
  # client-supplied id on insert, lists for an existing match before any
  # blind insert, and treats a 409 on insert as adopt.
  describe "adopt-before-insert (findings #19/#65)" do
    let(:fingerprint) { "a" * 64 }
    let(:event_data) do
      { fingerprint: fingerprint, title: "Pupil Free Day", start_date: "2026-10-12", all_day: true }
    end
    let(:deterministic_id) { Digest::SHA256.hexdigest("event:#{fingerprint}") }

    def stamped_event(id:, fingerprint:, kind:, summary: "Pupil Free Day", date: "2026-10-12")
      Google::Apis::CalendarV3::Event.new(
        id: id,
        summary: summary,
        start: Google::Apis::CalendarV3::EventDateTime.new(date: date),
        extended_properties: Google::Apis::CalendarV3::Event::ExtendedProperties.new(
          private: { "fingerprint" => fingerprint, "kind" => kind }
        ),
        html_link: "https://calendar.google.com/event?eid=#{id}"
      )
    end

    it "stamps fingerprint+kind and a deterministic base32hex id on insert" do
      captured = nil
      expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
        captured = gcal_event
        Google::Apis::CalendarV3::Event.new(id: gcal_event.id, html_link: "x")
      end

      sync_service.sync_event(event_data)

      expect(captured.extended_properties.private)
        .to eq({ "fingerprint" => fingerprint, "kind" => "event" })
      expect(captured.id).to eq(deterministic_id)
      expect(captured.id).to match(/\A[0-9a-v]{5,1024}\z/)
    end

    it "stamps kind=routine and a kind-scoped deterministic id on routine insert" do
      captured = nil
      expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
        captured = gcal_event
        Google::Apis::CalendarV3::Event.new(id: gcal_event.id, html_link: "x")
      end

      routine_fp = "b" * 64
      sync_service.sync_routine(
        fingerprint: routine_fp, title: "Sport Uniform", year_groups: ["Year 3"],
        days_of_week: %w[TU FR], start_date: "2026-05-04", reminder_time: "07:00"
      )

      expect(captured.extended_properties.private)
        .to eq({ "fingerprint" => routine_fp, "kind" => "routine" })
      expect(captured.id).to eq(Digest::SHA256.hexdigest("routine:#{routine_fp}"))
    end

    it "adopts a fingerprint-stamped existing event via patch instead of inserting" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      expect(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [existing]))
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-pre-existing", anything)
        .and_return(existing)

      result = sync_service.sync_event(event_data)

      expect(result).to eq(sync_status: "updated", cal_event_id: "gcal-pre-existing",
                           html_link: "https://calendar.google.com/event?eid=gcal-pre-existing")
    end

    it "does not adopt a stamped event of the other kind" do
      other_kind = stamped_event(id: "gcal-other-kind", fingerprint: fingerprint, kind: "routine")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [other_kind]))
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "adopts on a 409 duplicate insert by patching the deterministic id" do
      updated = Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "https://x")
      expect(calendar_service).to receive(:insert_event)
        .and_raise(Google::Apis::ClientError.new("duplicate", status_code: 409))
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", deterministic_id, anything)
        .and_return(updated)

      result = sync_service.sync_event(event_data)

      expect(result).to eq(sync_status: "updated", cal_event_id: deterministic_id, html_link: "https://x")
    end

    it "fails closed with SyncError and does not insert when the adoption list fails" do
      allow(calendar_service).to receive(:list_events)
        .and_raise(Google::Apis::ServerError.new("boom", status_code: 503))
      expect(calendar_service).not_to receive(:insert_event)

      expect { sync_service.sync_event(event_data) }.to raise_error(
        SchoolBell::Calendar::SyncError, "Calendar sync failed: Google::Apis::ServerError"
      ) { |error| expect(error.status_code).to eq(503) }
    end

    it "adopts an unstamped legacy event by summary+start in a window (finding #65)" do
      legacy = Google::Apis::CalendarV3::Event.new(
        id: "gcal-legacy-1", summary: "Pupil Free Day",
        start: Google::Apis::CalendarV3::EventDateTime.new(date: "2026-10-12"),
        html_link: "https://calendar.google.com/event?eid=legacy"
      )
      expect(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String), time_max: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [legacy]))
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-legacy-1", anything)
        .and_return(legacy)

      result = sync_service.sync_event(title: "Pupil Free Day", start_date: "2026-10-12", all_day: true)

      expect(result[:cal_event_id]).to eq("gcal-legacy-1")
      expect(result[:sync_status]).to eq("updated")
    end

    it "adopts a legacy timed event comparing wall-clock start ignoring UTC offset" do
      legacy = Google::Apis::CalendarV3::Event.new(
        id: "gcal-legacy-timed", summary: "P&C Meeting",
        start: Google::Apis::CalendarV3::EventDateTime.new(date_time: "2026-09-22T19:00:00+10:00"),
        html_link: "https://calendar.google.com/event?eid=legacy-timed"
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [legacy]))
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event).and_return(legacy)

      result = sync_service.sync_event(
        title: "P&C Meeting", start_date: "2026-09-22", start_time: "19:00", end_time: "20:30", all_day: false
      )

      expect(result[:cal_event_id]).to eq("gcal-legacy-timed")
    end

    it "inserts when the window holds only a different-summary event" do
      other = Google::Apis::CalendarV3::Event.new(
        id: "gcal-other", summary: "Book Week Parade",
        start: Google::Apis::CalendarV3::EventDateTime.new(date: "2026-10-12")
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [other]))
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: "gcal-new", html_link: "x"))
      expect(calendar_service).not_to receive(:patch_event)

      result = sync_service.sync_event(title: "Pupil Free Day", start_date: "2026-10-12", all_day: true)

      expect(result[:cal_event_id]).to eq("gcal-new")
    end

    it "adopts a legacy routine matching summary+start+recurrence" do
      routine_fp = "c" * 64
      routine = { fingerprint: routine_fp, title: "Sport Uniform", year_groups: ["Year 3"],
                  days_of_week: %w[TU FR], start_date: "2026-05-04", reminder_time: "07:00" }
      legacy = Google::Apis::CalendarV3::Event.new(
        id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
        start: Google::Apis::CalendarV3::EventDateTime.new(date_time: "2026-05-05T07:00:00+10:00"),
        recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=TU,FR"], html_link: "x"
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [legacy]))
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event).and_return(legacy)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-legacy-routine")
    end

    it "inserts a routine when the window event's recurrence differs" do
      routine_fp = "c" * 64
      routine = { fingerprint: routine_fp, title: "Sport Uniform", year_groups: ["Year 3"],
                  days_of_week: %w[MO], start_date: "2026-05-04", reminder_time: "07:00" }
      legacy = Google::Apis::CalendarV3::Event.new(
        id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
        start: Google::Apis::CalendarV3::EventDateTime.new(date_time: "2026-05-04T07:00:00+10:00"),
        recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=TU,FR"], html_link: "x"
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [legacy]))
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: "gcal-new-routine", html_link: "x"))
      expect(calendar_service).not_to receive(:patch_event)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-new-routine")
    end

    it "derives the stamp fingerprint via Deduper when the record carries none" do
      data = { title: "Pupil Free Day", start_date: "2026-10-12", all_day: true,
               year_groups: ["K-6"], location: "School Campus" }
      expected_fingerprint = SchoolBell::Calendar::Deduper.fingerprint(data)
      captured = nil
      expect(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{expected_fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: []))
      expect(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
        captured = gcal_event
        Google::Apis::CalendarV3::Event.new(id: gcal_event.id, html_link: "x")
      end

      sync_service.sync_event(data)

      expect(captured.extended_properties.private["fingerprint"]).to eq(expected_fingerprint)
    end

    it "falls through to insert when the adopted event vanishes before patch (404)" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [existing]))
      expect(calendar_service).to receive(:patch_event)
        .and_raise(Google::Apis::ClientError.new("Not Found", status_code: 404))
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:sync_status]).to eq("synced")
      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "falls through to insert when the adopted patch returns a cancelled event" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      cancelled = Google::Apis::CalendarV3::Event.new(id: "gcal-pre-existing", status: "cancelled")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [existing]))
      expect(calendar_service).to receive(:patch_event).and_return(cancelled)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:sync_status]).to eq("synced")
    end

    it "inserts once with a server id when a 409 id proves unpatchable (tombstone)" do
      captured_ids = []
      allow(calendar_service).to receive(:insert_event) do |_cal_id, gcal_event|
        captured_ids << gcal_event.id
        raise Google::Apis::ClientError.new("duplicate", status_code: 409) if captured_ids.size == 1

        Google::Apis::CalendarV3::Event.new(id: "gcal-fresh-server-id", html_link: "x")
      end
      expect(calendar_service).to receive(:patch_event)
        .with(anything, deterministic_id, anything)
        .and_raise(Google::Apis::ClientError.new("Gone", status_code: 410))

      result = sync_service.sync_event(event_data)

      expect(captured_ids).to eq([deterministic_id, nil])
      expect(result).to eq(sync_status: "synced", cal_event_id: "gcal-fresh-server-id", html_link: "x")
    end

    it "does not adopt a cancelled stamped event" do
      cancelled = stamped_event(id: "gcal-cancelled", fingerprint: fingerprint, kind: "event")
      cancelled.status = "cancelled"
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [cancelled]))
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "follows list pagination when searching by fingerprint" do
      existing = stamped_event(id: "gcal-page-2", fingerprint: fingerprint, kind: "event")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}", page_token: nil))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [], next_page_token: "tok-1"))
      allow(calendar_service).to receive(:list_events)
        .with(anything,
              hash_including(private_extended_property: "fingerprint=#{fingerprint}", page_token: "tok-1"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [existing]))
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event).and_return(existing)

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq("gcal-page-2")
    end

    it "adopts a legacy routine whose BYDAY order differs only cosmetically" do
      routine = { fingerprint: "c" * 64, title: "Sport Uniform", year_groups: ["Year 3"],
                  days_of_week: %w[TU FR], start_date: "2026-05-04", reminder_time: "07:00" }
      legacy = Google::Apis::CalendarV3::Event.new(
        id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
        start: Google::Apis::CalendarV3::EventDateTime.new(date_time: "2026-05-05T07:00:00+10:00"),
        recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=FR,TU"], html_link: "x"
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [legacy]))
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event).and_return(legacy)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-legacy-routine")
    end

    it "inserts when the window event is all-day but the built event is timed" do
      other = Google::Apis::CalendarV3::Event.new(
        id: "gcal-all-day", summary: "P&C Meeting",
        start: Google::Apis::CalendarV3::EventDateTime.new(date: "2026-09-22")
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [other]))
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: "gcal-new-timed", html_link: "x"))
      expect(calendar_service).not_to receive(:patch_event)

      result = sync_service.sync_event(
        title: "P&C Meeting", start_date: "2026-09-22", start_time: "19:00", end_time: "20:30", all_day: false
      )

      expect(result[:cal_event_id]).to eq("gcal-new-timed")
    end

    it "ignores an unstamped item returned by the fingerprint list" do
      unstamped = Google::Apis::CalendarV3::Event.new(id: "gcal-unstamped", summary: "Something Else")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [unstamped]))
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "ignores a stamped match whose id is blank" do
      blank_id = stamped_event(id: " ", fingerprint: fingerprint, kind: "event")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [blank_id]))
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "ignores a stamped event whose fingerprint stamp does not match the record" do
      other_fp = stamped_event(id: "gcal-other-fp", fingerprint: "b" * 64, kind: "event")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [other_fp]))
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
      expect(result[:sync_status]).to eq("synced")
    end

    it "does not adopt a cancelled legacy event from the summary-and-start window" do
      cancelled = Google::Apis::CalendarV3::Event.new(
        id: "gcal-cancelled-legacy", summary: "Pupil Free Day", status: "cancelled",
        start: Google::Apis::CalendarV3::EventDateTime.new(date: "2026-10-12")
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [cancelled]))
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
      expect(result[:sync_status]).to eq("synced")
    end

    it "does not adopt a window event with the same summary but no start" do
      no_start = Google::Apis::CalendarV3::Event.new(id: "gcal-no-start", summary: "Pupil Free Day")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [no_start]))
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "inserts a routine when the window event's recurrence has a part without a value" do
      routine = { fingerprint: "c" * 64, title: "Sport Uniform", year_groups: ["Year 3"],
                  days_of_week: %w[MO], start_date: "2026-05-04", reminder_time: "07:00" }
      legacy = Google::Apis::CalendarV3::Event.new(
        id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
        start: Google::Apis::CalendarV3::EventDateTime.new(date_time: "2026-05-04T07:00:00+10:00"),
        recurrence: ["WEEKLY"], html_link: "x"
      )
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(time_min: kind_of(String)))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [legacy]))
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: "gcal-new-routine", html_link: "x"))
      expect(calendar_service).not_to receive(:patch_event)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-new-routine")
    end

    it "wraps a non-detached patch failure on an adopted event instead of falling through to insert" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      allow(calendar_service).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: [existing]))
      expect(calendar_service).to receive(:patch_event)
        .and_raise(Google::Apis::ClientError.new("Bad Request", status_code: 400))
      expect(calendar_service).not_to receive(:insert_event)

      expect { sync_service.sync_event(event_data) }.to raise_error(
        SchoolBell::Calendar::SyncError, "Calendar sync failed: Google::Apis::ClientError"
      ) { |error| expect(error.status_code).to eq(400) }
    end

    it "retry after a lost insert response adopts the committed event (no second insert)" do
      fake = SyncServiceSpecFakeCalendar.new
      fake_service = described_class.new(
        calendar_id: "shared-family@group.calendar.google.com",
        calendar_timezone: "Australia/Sydney", service: fake
      )
      fake.fail_next_insert_after_commit!

      expect { fake_service.sync_event(event_data) }
        .to raise_error(SchoolBell::Calendar::SyncError)
      expect(fake.events.size).to eq(1)

      result = fake_service.sync_event(event_data)

      expect(fake.insert_calls).to eq(1)
      expect(fake.events.size).to eq(1)
      expect(result[:cal_event_id]).to eq(fake.events.first.id)
      expect(result[:sync_status]).to eq("updated")
    end

    it "concurrent retry against the fake calendar 409-adopts instead of duplicating" do
      fake = SyncServiceSpecFakeCalendar.new
      fake_service = described_class.new(
        calendar_id: "shared-family@group.calendar.google.com",
        calendar_timezone: "Australia/Sydney", service: fake
      )

      first = fake_service.sync_event(event_data)
      second = fake_service.sync_event(event_data)

      expect(fake.events.size).to eq(1)
      expect(second[:cal_event_id]).to eq(first[:cal_event_id])
    end
  end
end
