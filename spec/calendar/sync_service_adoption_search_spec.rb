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

    # rubocop:disable-next Metrics/ParameterLists
    def legacy_event(id:, summary:, date: nil, date_time: nil, recurrence: nil, status: nil, html_link: nil)
      attrs = { id: id, summary: summary }
      attrs[:status] = status if status
      attrs[:recurrence] = recurrence if recurrence
      attrs[:html_link] = html_link if html_link
      attrs[:start] = Google::Apis::CalendarV3::EventDateTime.new(date: date, date_time: date_time) if date || date_time
      Google::Apis::CalendarV3::Event.new(**attrs)
    end

    def stub_fingerprint_list(items, expect_call: false)
      receiver = expect_call ? expect(calendar_service) : allow(calendar_service)
      receiver.to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return(Google::Apis::CalendarV3::Events.new(items: items))
    end

    def stub_window_list(items, expect_call: false, with_time_max: false)
      matcher = { time_min: kind_of(String) }
      matcher[:time_max] = kind_of(String) if with_time_max
      receiver = expect_call ? expect(calendar_service) : allow(calendar_service)
      receiver.to receive(:list_events)
        .with(anything, hash_including(matcher))
        .and_return(Google::Apis::CalendarV3::Events.new(items: items))
    end

    it "adopts a fingerprint-stamped existing event via patch instead of inserting" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      stub_fingerprint_list([existing], expect_call: true)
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
      stub_fingerprint_list([other_kind])
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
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
      legacy = legacy_event(id: "gcal-legacy-1", summary: "Pupil Free Day", date: "2026-10-12",
                            html_link: "https://calendar.google.com/event?eid=legacy")
      stub_window_list([legacy], expect_call: true, with_time_max: true)
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-legacy-1", anything)
        .and_return(legacy)

      result = sync_service.sync_event(title: "Pupil Free Day", start_date: "2026-10-12", all_day: true)

      expect(result[:cal_event_id]).to eq("gcal-legacy-1")
      expect(result[:sync_status]).to eq("updated")
    end

    it "adopts a legacy timed event comparing wall-clock start ignoring UTC offset" do
      legacy = legacy_event(id: "gcal-legacy-timed", summary: "P&C Meeting",
                            date_time: "2026-09-22T19:00:00+10:00",
                            html_link: "https://calendar.google.com/event?eid=legacy-timed")
      stub_window_list([legacy])
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-legacy-timed", anything)
        .and_return(legacy)

      result = sync_service.sync_event(
        title: "P&C Meeting", start_date: "2026-09-22", start_time: "19:00", end_time: "20:30", all_day: false
      )

      expect(result[:cal_event_id]).to eq("gcal-legacy-timed")
    end

    it "inserts when the window holds only a different-summary event" do
      other = legacy_event(id: "gcal-other", summary: "Book Week Parade", date: "2026-10-12")
      stub_window_list([other])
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
      legacy = legacy_event(id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
                            date_time: "2026-05-05T07:00:00+10:00",
                            recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=TU,FR"], html_link: "x")
      stub_window_list([legacy])
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-legacy-routine", anything)
        .and_return(legacy)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-legacy-routine")
    end

    it "inserts a routine when the window event's recurrence differs" do
      routine_fp = "c" * 64
      routine = { fingerprint: routine_fp, title: "Sport Uniform", year_groups: ["Year 3"],
                  days_of_week: %w[MO], start_date: "2026-05-04", reminder_time: "07:00" }
      legacy = legacy_event(id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
                            date_time: "2026-05-04T07:00:00+10:00",
                            recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=TU,FR"], html_link: "x")
      stub_window_list([legacy])
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: "gcal-new-routine", html_link: "x"))
      expect(calendar_service).not_to receive(:patch_event)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-new-routine")
    end

    it "does not adopt a cancelled stamped event" do
      cancelled = stamped_event(id: "gcal-cancelled", fingerprint: fingerprint, kind: "event")
      cancelled.status = "cancelled"
      stub_fingerprint_list([cancelled])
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
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-page-2", anything)
        .and_return(existing)

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq("gcal-page-2")
    end

    it "adopts a legacy routine whose BYDAY order differs only cosmetically" do
      routine = { fingerprint: "c" * 64, title: "Sport Uniform", year_groups: ["Year 3"],
                  days_of_week: %w[TU FR], start_date: "2026-05-04", reminder_time: "07:00" }
      legacy = legacy_event(id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
                            date_time: "2026-05-05T07:00:00+10:00",
                            recurrence: ["RRULE:FREQ=WEEKLY;BYDAY=FR,TU"], html_link: "x")
      stub_window_list([legacy])
      expect(calendar_service).not_to receive(:insert_event)
      expect(calendar_service).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-legacy-routine", anything)
        .and_return(legacy)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-legacy-routine")
    end

    it "inserts when the window event is all-day but the built event is timed" do
      other = legacy_event(id: "gcal-all-day", summary: "P&C Meeting", date: "2026-09-22")
      stub_window_list([other])
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: "gcal-new-timed", html_link: "x"))
      expect(calendar_service).not_to receive(:patch_event)

      result = sync_service.sync_event(
        title: "P&C Meeting", start_date: "2026-09-22", start_time: "19:00", end_time: "20:30", all_day: false
      )

      expect(result[:cal_event_id]).to eq("gcal-new-timed")
    end

    it "ignores an unstamped item returned by the fingerprint list" do
      unstamped = legacy_event(id: "gcal-unstamped", summary: "Something Else")
      stub_fingerprint_list([unstamped])
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "ignores a stamped match whose id is blank" do
      blank_id = stamped_event(id: " ", fingerprint: fingerprint, kind: "event")
      stub_fingerprint_list([blank_id])
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "ignores a stamped event whose fingerprint stamp does not match the record" do
      other_fp = stamped_event(id: "gcal-other-fp", fingerprint: "b" * 64, kind: "event")
      stub_fingerprint_list([other_fp])
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
      expect(result[:sync_status]).to eq("synced")
    end

    it "does not adopt a cancelled legacy event from the summary-and-start window" do
      cancelled = legacy_event(id: "gcal-cancelled-legacy", summary: "Pupil Free Day",
                               status: "cancelled", date: "2026-10-12")
      stub_window_list([cancelled])
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
      expect(result[:sync_status]).to eq("synced")
    end

    it "does not adopt a window event with the same summary but no start" do
      no_start = legacy_event(id: "gcal-no-start", summary: "Pupil Free Day")
      stub_window_list([no_start])
      expect(calendar_service).not_to receive(:patch_event)
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: deterministic_id, html_link: "x"))

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "inserts a routine when the window event's recurrence has a part without a value" do
      routine = { fingerprint: "c" * 64, title: "Sport Uniform", year_groups: ["Year 3"],
                  days_of_week: %w[MO], start_date: "2026-05-04", reminder_time: "07:00" }
      legacy = legacy_event(id: "gcal-legacy-routine", summary: "Sport Uniform (Year 3)",
                            date_time: "2026-05-04T07:00:00+10:00",
                            recurrence: ["WEEKLY"], html_link: "x")
      stub_window_list([legacy])
      expect(calendar_service).to receive(:insert_event)
        .and_return(Google::Apis::CalendarV3::Event.new(id: "gcal-new-routine", html_link: "x"))
      expect(calendar_service).not_to receive(:patch_event)

      result = sync_service.sync_routine(routine)

      expect(result[:cal_event_id]).to eq("gcal-new-routine")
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
