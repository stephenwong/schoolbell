# frozen_string_literal: true

require "spec_helper"
require "digest"
require_relative "../../lib/calendar/calendar_client"
require_relative "../../lib/calendar/sync_service"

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

  describe "#sync_event" do
    let(:created_event) do
      { "id" => "gcal-evt-123", "htmlLink" => "https://calendar.google.com/event?eid=123" }
    end

    it "inserts a new timed event built by EventBuilder, in the calendar's timezone" do
      event_data = {
        title: "P&C Meeting",
        start_date: "2026-09-22",
        start_time: "19:00",
        end_time: "20:30",
        all_day: false,
        source_quote: "See https://evil.example.com/phish"
      }
      captured_event = nil
      expect(calendar_client).to receive(:insert_event) do |cal_id, gcal_event, **kwargs|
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
      expect(captured_event["summary"]).to eq("P&C Meeting")
      expect(captured_event["start"]).to include("dateTime" => "2026-09-22T19:00:00", "timeZone" => "Australia/Sydney")
      expect(captured_event["end"]["dateTime"]).to eq("2026-09-22T20:30:00")
      expect(captured_event["description"]).not_to include("https://evil.example.com")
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
        updated = { "id" => "gcal-existing-99", "htmlLink" => "https://calendar.google.com/event?eid=99" }
        expect(calendar_client).to receive(:patch_event) do |cal_id, event_id, gcal_event, **kwargs|
          expect(cal_id).to eq("shared-family@group.calendar.google.com")
          expect(event_id).to eq("gcal-existing-99")
          expect(gcal_event["summary"]).to eq("Book Week Parade")
          expect(gcal_event).to include("location" => nil) # no location, so the PATCH must clear it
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

      it "returns detached status on 404 or 410 without auto-recreating" do
        expect(calendar_client).not_to receive(:insert_event)

        [404, 410].each do |code|
          error = SchoolBell::Calendar::CalendarClient::Error.new("gone", status_code: code)
          expect(calendar_client).to receive(:patch_event).and_raise(error)

          expect(sync_service.sync_event(existing_event))
            .to eq(sync_status: "detached", cal_event_id: "gcal-existing-99")
        end
      end

      it "doesn't call an event deleted when this parent can't open the calendar" do
        error = SchoolBell::Calendar::CalendarClient::Error.new("Not Found", status_code: 404)
        allow(calendar_client).to receive(:patch_event).and_raise(error)
        allow(calendar_client).to receive(:list_events).with(anything, max_results: 1).and_raise(error)

        expect { sync_service.sync_event(existing_event) }
          .to raise_error(SchoolBell::Calendar::SyncError) { |raised| expect(raised.status_code).to eq(404) }
      end

      it "returns detached status when Google patches an event that was deleted there" do
        expect(calendar_client).to receive(:patch_event)
          .and_return({ "id" => "gcal-existing-99", "status" => "cancelled" })

        result = sync_service.sync_event(existing_event)
        expect(result).to eq(sync_status: "detached", cal_event_id: "gcal-existing-99")
      end

      it "carries the Calendar status_code on SyncError from patch failures (finding #52)" do
        [400, 429].each do |code|
          expect(calendar_client).to receive(:patch_event)
            .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("api error", status_code: code))

          expect { sync_service.sync_event(existing_event) }.to raise_error(
            SchoolBell::Calendar::SyncError, "Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error"
          ) { |error| expect(error.status_code).to eq(code) }
        end
      end
    end

    it "carries Calendar status_code on SyncError from insert failures, message unchanged (finding #52)" do
      [401, 403, 429].each do |code|
        expect(calendar_client).to receive(:insert_event)
          .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("api error", status_code: code))

        expect { sync_service.sync_event(title: "New", start_date: "2026-10-12", all_day: true) }
          .to raise_error(SchoolBell::Calendar::SyncError,
                          "Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error") do |error|
          expect(error.status_code).to eq(code)
        end
      end
    end

    it "leaves status_code nil for transport failures carrying none (finding #52)" do
      expect(calendar_client).to receive(:insert_event)
        .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("transport failure"))

      expect { sync_service.sync_event(title: "New", start_date: "2026-10-12", all_day: true) }
        .to raise_error(SchoolBell::Calendar::SyncError, /Calendar sync failed/) do |error|
        expect(error.status_code).to be_nil
      end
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
      created = { "id" => "gcal-rt-1", "htmlLink" => "https://calendar.google.com/event?eid=rt1" }
      expect(calendar_client).to receive(:insert_event) do |cal_id, gcal_event|
        expect(cal_id).to eq("shared-family@group.calendar.google.com")
        expect(gcal_event["summary"]).to eq("Sport Uniform (Year 3)")
        expect(gcal_event["recurrence"]).to eq(["RRULE:FREQ=WEEKLY;BYDAY=TU,FR"])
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
      error = SchoolBell::Calendar::CalendarClient::Error.new("Not Found", status_code: 404)
      expect(calendar_client).to receive(:patch_event).with(
        "shared-family@group.calendar.google.com", "gcal-rt-99", anything
      ).and_raise(error)

      result = sync_service.sync_routine(existing)
      expect(result).to eq(sync_status: "detached", cal_event_id: "gcal-rt-99")
    end

    describe "with every day skipped" do
      let(:empty) do
        routine_data.merge(days_of_week: ["TU"], end_date: "2026-05-12", skip_dates: %w[2026-05-05 2026-05-12],
                           fingerprint: "b" * 64)
      end
      let(:refusal) { SchoolBell::Calendar::NothingLeftError }

      it "only checks that the calendar still has it, and changes nothing there" do
        stamp = { "extendedProperties" => { "private" => { "fingerprint" => "b" * 64, "kind" => "routine" } } }
        expect(calendar_client).to receive(:patch_event).twice.with(anything, "gcal-rt-9", stamp)
                                                        .and_return({ "id" => "gcal-rt-9", "status" => "confirmed" },
                                                                    { "id" => "gcal-rt-9", "status" => "cancelled" })
        linked = empty.merge(cal_event_id: "gcal-rt-9")

        expect { sync_service.sync_routine(linked) }
          .to raise_error(refusal, /keep it, or take it out of Google Calendar with Skip on the Routines page\./)
        expect(sync_service.sync_routine(linked)).to include(sync_status: "detached")
      end

      it "makes no call for one that was never added" do
        %i[patch_event insert_event].each { |call| expect(calendar_client).not_to receive(call) }

        expect { sync_service.sync_routine(empty) }.to raise_error(refusal, /Also on days with no school/)
      end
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
      {
        "id" => id,
        "summary" => summary,
        "start" => { "date" => date },
        "extendedProperties" => { "private" => { "fingerprint" => fingerprint, "kind" => kind } },
        "htmlLink" => "https://calendar.google.com/event?eid=#{id}"
      }
    end

    it "stamps fingerprint+kind and a deterministic base32hex id on insert" do
      captured = nil
      expect(calendar_client).to receive(:insert_event) do |_cal_id, gcal_event|
        captured = gcal_event
        { "id" => gcal_event["id"], "htmlLink" => "x" }
      end

      sync_service.sync_event(event_data)

      expect(captured["extendedProperties"]["private"])
        .to eq({ "fingerprint" => fingerprint, "kind" => "event" })
      expect(captured["id"]).to eq(deterministic_id)
      expect(captured["id"]).to match(/\A[0-9a-v]{5,1024}\z/)
    end

    it "stamps kind=routine and a kind-scoped deterministic id on routine insert" do
      captured = nil
      expect(calendar_client).to receive(:insert_event) do |_cal_id, gcal_event|
        captured = gcal_event
        { "id" => gcal_event["id"], "htmlLink" => "x" }
      end

      routine_fp = "b" * 64
      sync_service.sync_routine(
        fingerprint: routine_fp, title: "Sport Uniform", year_groups: ["Year 3"],
        days_of_week: %w[TU FR], start_date: "2026-05-04", reminder_time: "07:00"
      )

      expect(captured["extendedProperties"]["private"])
        .to eq({ "fingerprint" => routine_fp, "kind" => "routine" })
      expect(captured["id"]).to eq(Digest::SHA256.hexdigest("routine:#{routine_fp}"))
    end

    it "adopts on a 409 duplicate insert by patching the deterministic id" do
      updated = { "id" => deterministic_id, "htmlLink" => "https://x" }
      expect(calendar_client).to receive(:insert_event)
        .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("duplicate", status_code: 409))
      expect(calendar_client).to receive(:patch_event)
        .with("shared-family@group.calendar.google.com", deterministic_id, anything)
        .and_return(updated)

      result = sync_service.sync_event(event_data)

      expect(result).to eq(sync_status: "updated", cal_event_id: deterministic_id, html_link: "https://x")
    end

    it "derives the stamp fingerprint via Deduper when the record carries none" do
      data = { title: "Pupil Free Day", start_date: "2026-10-12", all_day: true,
               year_groups: ["K-6"], location: "School Campus" }
      expected_fingerprint = SchoolBell::Dedup::Deduper.fingerprint(data)
      captured = nil
      expect(calendar_client).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{expected_fingerprint}"))
        .and_return({ "items" => [] })
      expect(calendar_client).to receive(:insert_event) do |_cal_id, gcal_event|
        captured = gcal_event
        { "id" => gcal_event["id"], "htmlLink" => "x" }
      end

      sync_service.sync_event(data)

      expect(captured["extendedProperties"]["private"]["fingerprint"]).to eq(expected_fingerprint)
    end

    it "falls through to insert when the adopted event vanishes before patch (404)" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      allow(calendar_client).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return({ "items" => [existing] })
      expect(calendar_client).to receive(:patch_event)
        .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("Not Found", status_code: 404))
      expect(calendar_client).to receive(:insert_event)
        .and_return({ "id" => deterministic_id, "htmlLink" => "x" })

      result = sync_service.sync_event(event_data)

      expect(result[:sync_status]).to eq("synced")
      expect(result[:cal_event_id]).to eq(deterministic_id)
    end

    it "falls through to insert when the adopted patch returns a cancelled event" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      cancelled = { "id" => "gcal-pre-existing", "status" => "cancelled" }
      allow(calendar_client).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return({ "items" => [existing] })
      expect(calendar_client).to receive(:patch_event).and_return(cancelled)
      expect(calendar_client).to receive(:insert_event)
        .and_return({ "id" => deterministic_id, "htmlLink" => "x" })

      result = sync_service.sync_event(event_data)

      expect(result[:sync_status]).to eq("synced")
    end

    it "inserts once with a server id when a 409 id proves unpatchable (tombstone)" do
      captured_ids = []
      allow(calendar_client).to receive(:insert_event) do |_cal_id, gcal_event|
        captured_ids << gcal_event["id"]
        raise SchoolBell::Calendar::CalendarClient::Error.new("duplicate", status_code: 409) if captured_ids.size == 1

        { "id" => "gcal-fresh-server-id", "htmlLink" => "x" }
      end
      expect(calendar_client).to receive(:patch_event)
        .with(anything, deterministic_id, anything)
        .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("Gone", status_code: 410))

      result = sync_service.sync_event(event_data)

      expect(captured_ids).to eq([deterministic_id, nil])
      expect(result).to eq(sync_status: "synced", cal_event_id: "gcal-fresh-server-id", html_link: "x")
    end

    it "wraps a non-detached patch failure on an adopted event instead of falling through to insert" do
      existing = stamped_event(id: "gcal-pre-existing", fingerprint: fingerprint, kind: "event")
      allow(calendar_client).to receive(:list_events)
        .with(anything, hash_including(private_extended_property: "fingerprint=#{fingerprint}"))
        .and_return({ "items" => [existing] })
      expect(calendar_client).to receive(:patch_event)
        .and_raise(SchoolBell::Calendar::CalendarClient::Error.new("Bad Request", status_code: 400))
      expect(calendar_client).not_to receive(:insert_event)

      expect { sync_service.sync_event(event_data) }.to raise_error(
        SchoolBell::Calendar::SyncError, "Calendar sync failed: SchoolBell::Calendar::CalendarClient::Error"
      ) { |error| expect(error.status_code).to eq(400) }
    end
  end

  it "removes an entry, counting a missing one as removed only if the calendar opens" do
    error = SchoolBell::Calendar::CalendarClient::Error
    expect(calendar_client).to receive(:delete_event).with("shared-family@group.calendar.google.com", "e1")
    sync_service.remove_entry("e1")

    allow(calendar_client).to receive(:list_events).and_return({ "items" => [] })
    [404, 410].each do |code|
      allow(calendar_client).to receive(:delete_event).and_raise(error.new("gone", status_code: code))
      expect { sync_service.remove_entry("e1") }.not_to raise_error
    end

    allow(calendar_client).to receive(:list_events).and_raise(error.new("no calendar", status_code: 404))
    expect { sync_service.remove_entry("e1") }.to raise_error(SchoolBell::Calendar::SyncError)

    allow(calendar_client).to receive(:delete_event).and_raise(error.new("expired", status_code: 401))
    expect { sync_service.remove_entry("e1") }
      .to raise_error(SchoolBell::Calendar::SyncError) { |raised| expect(raised.status_code).to eq(401) }
  end
end
