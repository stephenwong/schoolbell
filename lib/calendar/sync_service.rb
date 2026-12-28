# frozen_string_literal: true

require "date"
require_relative "sync_service/adoption_search"
require_relative "sync_service/reminders"
require "digest"
require_relative "calendar_client"
require_relative "../dedup/deduper"
require_relative "event_builder"
require_relative "../field_lookup"
require_relative "errors"
require_relative "routine_builder"

module SchoolBell
  module Calendar
    # Idempotent Google Calendar sync over plain camelCase hash payloads
    # (BL-021 Phase 3a, ADR-022). The injected client is a CalendarClient
    # (or a duck-compatible stand-in in specs).
    class SyncService
      include AdoptionSearch
      include Reminders

      DETACHED_STATUS_CODES = [404, 410].freeze
      CONFLICT_STATUS_CODE = 409
      LIST_PAGE_LIMIT = 5
      LIST_MAX_RESULTS = 250

      def initialize(calendar_id:, calendar_timezone:, client:)
        @calendar_id = calendar_id
        @calendar_timezone = calendar_timezone
        @client = client
        @event_builder = EventBuilder.new(calendar_timezone: calendar_timezone)
        @routine_builder = RoutineBuilder.new(calendar_timezone: calendar_timezone)
        @reminder_builder = ReminderBuilder.new
        @care_reminder_builder = CareReminderBuilder.new(calendar_timezone: calendar_timezone)
      end

      def sync_event(event)
        upsert(event, @event_builder, kind: "event")
      end

      def sync_routine(routine)
        upsert(routine, @routine_builder, kind: "routine")
      rescue NothingLeftError
        calendar_id = FieldLookup.non_empty_str(routine, :cal_event_id)
        raise unless calendar_id

        gone_from_calendar(routine, calendar_id) || raise(NothingLeftError, <<~TEXT.tr("\n", " ").strip)
          #{NothingLeftError::REASON}, or take it out of Google Calendar with Skip on the Routines page.
        TEXT
      end

      # Takes an entry out of the calendar (BL-044). One that has already gone counts
      # as removed.
      def remove_entry(event_id)
        @client.delete_event(@calendar_id, event_id)
        nil
      rescue CalendarClient::Error => e
        raise_sync_error(e) unless DETACHED_STATUS_CODES.include?(e.status_code)

        confirm_calendar_opens
      end

      private

      def upsert(record, builder, kind:)
        data = record || {}
        gcal_event = builder.build(data)
        fingerprint = record_fingerprint(data, kind)
        stamp_extended_properties(gcal_event, kind: kind, fingerprint: fingerprint)
        cal_event_id = FieldLookup.non_empty_str(data, :cal_event_id)

        if cal_event_id
          patch_existing_event(cal_event_id, gcal_event)
        else
          insert_new_event(gcal_event, kind: kind, fingerprint: fingerprint)
        end
      end

      # Sends only the stamp, which changes nothing that a parent would see.
      def gone_from_calendar(routine, calendar_id)
        stamp = {}
        stamp_extended_properties(stamp, kind: "routine", fingerprint: record_fingerprint(routine, "routine"))
        result = patch_existing_event(calendar_id, stamp)
        result if result[:sync_status] == "detached"
      end

      # Prefer the stored document fingerprint (stable across edits); fall
      # back to the Deduper fingerprints for payloads without one.
      def record_fingerprint(data, kind)
        stored = FieldLookup.non_empty_str(data, :fingerprint)
        return stored if stored

        kind == "routine" ? Dedup::Deduper.routine_fingerprint(data) : Dedup::Deduper.fingerprint(data)
      end

      # record_fingerprint always yields a non-empty string (stored value
      # or a Deduper hexdigest), so the stamp is unconditional.
      def stamp_extended_properties(gcal_event, kind:, fingerprint:)
        gcal_event["extendedProperties"] = { "private" => { "fingerprint" => fingerprint, "kind" => kind } }
      end

      # Google accepts client-supplied event ids on insert in base32hex
      # ([0-9a-v], 5-1024 chars); a SHA-256 hex digest is a valid subset.
      def deterministic_event_id(kind, fingerprint)
        Digest::SHA256.hexdigest("#{kind}:#{fingerprint}")
      end

      # Adopt-before-insert (findings #19/#65): never blind-insert when an
      # existing event for this record can be found. Adoption list failures
      # fail closed (see find_existing_event): a blind insert could duplicate
      # a pre-stamp legacy event, whose server-assigned id can never answer
      # the deterministic-id 409 backstop.
      def insert_new_event(gcal_event, kind:, fingerprint:)
        adopted = adopt_existing_event(gcal_event, kind: kind, fingerprint: fingerprint)
        return adopted if adopted

        deterministic_id = deterministic_event_id(kind, fingerprint)
        gcal_event["id"] = deterministic_id
        perform_insert(gcal_event, deterministic_id)
      end

      def perform_insert(gcal_event, deterministic_id)
        result = @client.insert_event(@calendar_id, gcal_event)
        sync_result("synced", result)
      rescue CalendarClient::Error => e
        raise_sync_error(e) unless conflict?(e)

        adopt_after_conflict(gcal_event, deterministic_id)
      end

      def conflict?(error)
        error.status_code == CONFLICT_STATUS_CODE
      end

      # A 409 means the deterministic id already exists (a concurrent or
      # earlier insert whose response/persist was lost). Patch it instead
      # of inserting a duplicate. Only when that id proves unpatchable
      # (404/410, or a cancelled tombstone) do we insert once more with a
      # server-assigned id -- never a third blind attempt with the same id.
      def adopt_after_conflict(gcal_event, deterministic_id)
        adopted = patch_adopted_event(deterministic_id, gcal_event)
        return adopted if adopted

        gcal_event.delete("id")
        result = @client.insert_event(@calendar_id, gcal_event)
        sync_result("synced", result)
      rescue CalendarClient::Error => e
        raise_sync_error(e)
      end

      # Patch an adopted event with the freshly built payload. Returns nil
      # when the event vanished (404/410) or is a cancelled tombstone, so
      # callers fall through to insert; other Calendar errors are wrapped.
      def patch_adopted_event(existing_id, gcal_event)
        gcal_event["id"] = existing_id
        gcal_event["status"] = "confirmed"
        result = patch_with_detached(existing_id, gcal_event)
        return nil if result == :detached

        sync_result("updated", result, fallback_cal_event_id: existing_id)
      end

      def patch_existing_event(cal_event_id, gcal_event)
        result = patch_with_detached(cal_event_id, gcal_event)
        return sync_result("updated", result, fallback_cal_event_id: cal_event_id) unless result == :detached

        confirm_calendar_opens
        { sync_status: "detached", cal_event_id: cal_event_id }
      end

      # Google gives the same answer for a deleted event and for a calendar that
      # this parent can't open, so check the calendar before calling it deleted.
      def confirm_calendar_opens
        @client.list_events(@calendar_id, max_results: 1)
        nil
      rescue CalendarClient::Error => e
        raise_sync_error(e)
      end

      # Google can also accept a change to a deleted event, which stays deleted.
      def patch_with_detached(event_id, gcal_event)
        result = @client.patch_event(@calendar_id, event_id, gcal_event)
        result["status"] == "cancelled" ? :detached : result
      rescue CalendarClient::Error => e
        return :detached if DETACHED_STATUS_CODES.include?(e.status_code)

        raise_sync_error(e)
      end

      def sync_result(status, result, fallback_cal_event_id: nil)
        {
          sync_status: status,
          cal_event_id: result["id"] || fallback_cal_event_id,
          html_link: result["htmlLink"]
        }
      end

      # Finding #52: carry the Calendar status_code (nil for transport
      # failures) so routes can map 401/400 precisely.
      def raise_sync_error(error)
        raise SyncError.new("Calendar sync failed: #{error.class}", status_code: error.status_code)
      end
    end
  end
end
