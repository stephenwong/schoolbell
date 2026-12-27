# frozen_string_literal: true

require "spec_helper"
require "digest"
require_relative "../../lib/calendar/calendar_client"
require_relative "../../lib/calendar/sync_service"

# Stateful stand-in honouring the CalendarClient surface SyncService uses
# (insert/list/patch with plain hash payloads): private extended-property list
# filtering works, and an insert can commit then raise (lost response) to
# exercise retry adoption.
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
    stored = {
      "id" => gcal_event["id"] || "gcal-fake-#{@events.size + 1}",
      "summary" => gcal_event["summary"],
      "start" => gcal_event["start"],
      "end" => gcal_event["end"],
      "recurrence" => gcal_event["recurrence"],
      "extendedProperties" => gcal_event["extendedProperties"],
      "htmlLink" => "https://calendar.google.com/event?eid=fake"
    }
    @events << stored
    if @fail_next_insert_after_commit
      @fail_next_insert_after_commit = false
      raise SchoolBell::Calendar::CalendarClient::Error, "response lost"
    end
    stored
  end

  def patch_event(_cal_id, event_id, gcal_event)
    @patch_calls += 1
    found = @events.find { |e| e["id"] == event_id }
    raise SchoolBell::Calendar::CalendarClient::Error.new("Not Found", status_code: 404) unless found

    found["summary"] = gcal_event["summary"]
    found
  end

  def list_events(_cal_id, **kwargs)
    items = @events.reject { |e| e["status"] == "cancelled" }
    property = kwargs[:private_extended_property]
    if property
      key, value = property.split("=", 2)
      items = items.select { |e| e.dig("extendedProperties", "private", key) == value }
    end
    { "items" => items }
  end
end

RSpec.describe SchoolBell::Calendar::SyncService do
  let(:calendar_client) { instance_double(SchoolBell::Calendar::CalendarClient) }
  let(:sync_service) do
    described_class.new(
      calendar_id: "shared-family@group.calendar.google.com",
      calendar_timezone: "Australia/Sydney",
      client: calendar_client
    )
  end

  before do
    allow(calendar_client).to receive(:list_events)
      .and_return({ "items" => [] })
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
      {
        "id" => id,
        "summary" => summary,
        "start" => { "date" => date },
        "extendedProperties" => { "private" => { "fingerprint" => fingerprint, "kind" => kind } },
        "htmlLink" => "https://calendar.google.com/event?eid=#{id}"
      }
    end

    # rubocop:disable-next Metrics/ParameterLists
    def legacy_event(id:, summary:, date: nil, date_time: nil, recurrence: nil, status: nil, html_link: nil)
      attrs = { "id" => id, "summary" => summary }
      attrs["status"] = status if status
      attrs["recurrence"] = recurrence if recurrence
      attrs["htmlLink"] = html_link if html_link
      attrs["start"] = { "date" => date, "dateTime" => date_time }.compact if date || date_time
      attrs
    end

    def stub_fingerprint_list(items, expect_call: false)
      receiver = expect_call ? expect(calendar_client) : allow(calendar_client)
      receiver.to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return({ "items" => items })
    end

    def stub_window_list(items, expect_call: false, with_time_max: false)
      matcher = { time_min: kind_of(String) }
      matcher[:time_max] = kind_of(String) if with_time_max
      receiver = expect_call ? expect(calendar_client) : allow(calendar_client)
      receiver.to receive(:list_events)
        .with(anything, hash_including(matcher))
        .and_return({ "items" => items })
    end

    def allow_insert_and_patch
      allow(calendar_client).to receive_messages(insert_event: { "id" => "gcal-new" },
                                                 patch_event: { "id" => "gcal-old" })
    end

    it "adopts a fingerprint-stamped existing event via patch instead of inserting" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      stub_fingerprint_list([existing], expect_call: true)
      expect(calendar_client).not_to receive(:insert_event)
      expect(calendar_client).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-pre-existing", anything)
        .and_return(existing)

      result = sync_service.sync_event(event_data)

      expect(result).to eq(sync_status: "updated", cal_event_id: "gcal-pre-existing",
                           html_link: "https://calendar.google.com/event?eid=gcal-pre-existing")
    end

    it "takes over neither an event nor a routine entry stamped as a reminder" do
      stub_window_list([stamped_event(id: "r1", fingerprint: fingerprint, kind: "reminder")])
      allow(calendar_client).to receive(:insert_event).and_return({ "id" => "new" })
      expect(calendar_client).not_to receive(:patch_event)

      routine = { fingerprint: fingerprint, title: "Pupil Free Day", days_of_week: ["MO"], start_date: "2026-10-12" }
      ids = [sync_service.sync_event(event_data), sync_service.sync_routine(routine)]

      expect(ids.map { |result| result[:cal_event_id] }).to eq(%w[new new])
    end

    it "fails closed with SyncError and does not insert when the adoption list fails" do
      allow(calendar_client).to receive(:list_events)
        .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("boom", status_code: 503))
      expect(calendar_client).not_to receive(:insert_event)

      expect { sync_service.sync_event(event_data) }.to raise_error(
        SchoolBell::Calendar::SyncError, "Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error"
      ) { |error| expect(error.status_code).to eq(503) }
    end

    it "adopts an unstamped legacy event by summary+start in a window (finding #65)" do
      legacy = legacy_event(id: "gcal-legacy-1", summary: "Pupil Free Day", date: "2026-10-12",
                            html_link: "https://calendar.google.com/event?eid=legacy")
      stub_window_list([legacy], expect_call: true, with_time_max: true)
      expect(calendar_client).not_to receive(:insert_event)
      expect(calendar_client).to receive(:patch_event)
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
      expect(calendar_client).not_to receive(:insert_event)
      expect(calendar_client).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-legacy-timed", anything)
        .and_return(legacy)

      result = sync_service.sync_event(
        title: "P&C Meeting", start_date: "2026-09-22", start_time: "19:00", end_time: "20:30", all_day: false
      )

      expect(result[:cal_event_id]).to eq("gcal-legacy-timed")
    end

    it "follows list pagination when searching by fingerprint" do
      existing = stamped_event(id: "gcal-page-2", fingerprint: fingerprint, kind: "event")
      allow(calendar_client).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}", page_token: nil))
        .and_return({ "items" => [], "nextPageToken" => "tok-1" })
      allow(calendar_client).to receive(:list_events)
        .with(anything,
              hash_including(private_extended_property: "fingerprint=#{fingerprint}", page_token: "tok-1"))
        .and_return({ "items" => [existing] })
      expect(calendar_client).not_to receive(:insert_event)
      expect(calendar_client).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", "gcal-page-2", anything)
        .and_return(existing)

      result = sync_service.sync_event(event_data)

      expect(result[:cal_event_id]).to eq("gcal-page-2")
    end

    it "ignores stamped entries that are not this record's live event" do
      allow_insert_and_patch
      stamped = ->(**over) { stamped_event(id: "gcal-old", fingerprint: fingerprint, kind: "event", **over) }
      entries = {
        "other kind" => stamped.call(kind: "routine"),
        "cancelled" => stamped.call.merge("status" => "cancelled"),
        "no stamp" => legacy_event(id: "gcal-old", summary: "Something Else"),
        "blank id" => stamped.call(id: " "),
        "other fingerprint" => stamped.call(fingerprint: "b" * 64)
      }

      statuses = entries.transform_values do |entry|
        stub_fingerprint_list([entry])
        sync_service.sync_event(event_data)[:sync_status]
      end

      expect(statuses).to eq(entries.transform_values { "synced" })
    end

    it "ignores entries found by title and date that are not the same event" do
      allow_insert_and_patch
      same = { id: "gcal-old", summary: "Pupil Free Day", date: "2026-10-12" }
      timed = { title: "P&C Meeting", start_date: "2026-09-22", start_time: "19:00", end_time: "20:30",
                all_day: false }
      rows = {
        "another record's stamp" => [event_data, stamped_event(id: "gcal-old", fingerprint: "b" * 64, kind: "event")],
        "other title" => [event_data, legacy_event(**same, summary: "Book Week Parade")],
        "cancelled" => [event_data, legacy_event(**same, status: "cancelled")],
        "no start" => [event_data, legacy_event(**same, date: nil)],
        "all-day against timed" => [timed, legacy_event(**same, summary: "P&C Meeting", date: "2026-09-22")]
      }

      statuses = rows.transform_values do |(record, entry)|
        stub_window_list([entry])
        sync_service.sync_event(record)[:sync_status]
      end

      expect(statuses).to eq(rows.transform_values { "synced" })
    end

    it "adopts a legacy routine only when its repeat rule matches" do
      allow_insert_and_patch
      rows = {
        "same days" => [%w[TU FR], "05", "RRULE:FREQ=WEEKLY;BYDAY=TU,FR", "updated"],
        "same days in another order" => [%w[TU FR], "05", "RRULE:FREQ=WEEKLY;BYDAY=FR,TU", "updated"],
        "different days" => [%w[MO], "04", "RRULE:FREQ=WEEKLY;BYDAY=TU,FR", "synced"],
        "rule with a missing value" => [%w[MO], "04", "WEEKLY", "synced"],
        "same days, saved without skipping any" => [%w[TU FR], "05", "RRULE:FREQ=WEEKLY;BYDAY=TU,FR", "updated",
                                                    { skip_dates: ["2026-05-08"] }]
      }

      statuses = rows.transform_values do |(days, day, rule, _, skips)|
        stub_window_list([legacy_event(id: "gcal-old", summary: "Sport Uniform (Year 3)",
                                       date_time: "2026-05-#{day}T07:00:00+10:00", recurrence: [rule])])
        sync_service.sync_routine(fingerprint: "c" * 64, title: "Sport Uniform", year_groups: ["Year 3"],
                                  days_of_week: days, start_date: "2026-05-04", reminder_time: "07:00",
                                  **skips.to_h)[:sync_status]
      end

      expect(statuses).to eq(rows.transform_values { |row| row[3] })
    end

    it "retry after a lost insert response adopts the committed event (no second insert)" do
      fake = SyncServiceSpecFakeCalendar.new
      fake_service = described_class.new(
        calendar_id: "shared-family@group.calendar.google.com",
        calendar_timezone: "Australia/Sydney", client: fake
      )
      fake.fail_next_insert_after_commit!

      expect { fake_service.sync_event(event_data) }
        .to raise_error(SchoolBell::Calendar::SyncError)
      expect(fake.events.size).to eq(1)

      result = fake_service.sync_event(event_data)

      expect(fake.insert_calls).to eq(1)
      expect(fake.events.size).to eq(1)
      expect(result[:cal_event_id]).to eq(fake.events.first["id"])
      expect(result[:sync_status]).to eq("updated")
    end
  end
end
