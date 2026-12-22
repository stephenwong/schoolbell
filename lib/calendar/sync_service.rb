# frozen_string_literal: true

require "date"
require "digest"
require "google/apis/calendar_v3"
require_relative "deduper"
require_relative "event_builder"
require_relative "field_lookup"
require_relative "routine_builder"

module SchoolBell
  module Calendar
    class SyncError < StandardError
      attr_reader :status_code

      def initialize(message = nil, status_code: nil)
        super(message)
        @status_code = status_code
      end
    end

    class SyncService
      DETACHED_STATUS_CODES = [404, 410].freeze
      CONFLICT_STATUS_CODE = 409
      DEFAULT_DURATION_SECONDS = EventBuilder::DEFAULT_DURATION_SECONDS
      URL_PATTERN = EventBuilder::URL_PATTERN
      LIST_PAGE_LIMIT = 5
      LIST_MAX_RESULTS = 250

      def initialize(calendar_id:, calendar_timezone:, service:)
        @calendar_id = calendar_id
        @calendar_timezone = calendar_timezone
        @service = service
        @event_builder = EventBuilder.new(calendar_timezone: calendar_timezone)
        @routine_builder = RoutineBuilder.new(calendar_timezone: calendar_timezone)
      end

      def sync_event(event)
        upsert(event, @event_builder, kind: "event")
      end

      def sync_routine(routine)
        upsert(routine, @routine_builder, kind: "routine")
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

      # Prefer the stored document fingerprint (stable across edits); fall
      # back to the Deduper fingerprints for payloads without one.
      def record_fingerprint(data, kind)
        stored = FieldLookup.non_empty_str(data, :fingerprint)
        return stored if stored

        kind == "routine" ? Deduper.routine_fingerprint(data) : Deduper.fingerprint(data)
      end

      # record_fingerprint always yields a non-empty string (stored value
      # or a Deduper hexdigest), so the stamp is unconditional.
      def stamp_extended_properties(gcal_event, kind:, fingerprint:)
        gcal_event.extended_properties = Google::Apis::CalendarV3::Event::ExtendedProperties.new(
          private: { "fingerprint" => fingerprint, "kind" => kind }
        )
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
        gcal_event.id = deterministic_id
        perform_insert(gcal_event, deterministic_id)
      end

      def perform_insert(gcal_event, deterministic_id)
        result = @service.insert_event(@calendar_id, gcal_event)
        sync_result("synced", result)
      rescue Google::Apis::ClientError => e
        raise_sync_error(e) unless conflict?(e)

        adopt_after_conflict(gcal_event, deterministic_id)
      rescue Google::Apis::Error => e
        raise_sync_error(e)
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

        gcal_event.id = nil
        result = @service.insert_event(@calendar_id, gcal_event)
        sync_result("synced", result)
      rescue Google::Apis::Error => e
        raise_sync_error(e)
      end

      def adopt_existing_event(gcal_event, kind:, fingerprint:)
        existing = find_existing_event(gcal_event, kind: kind, fingerprint: fingerprint)
        return nil unless existing

        existing_id = existing.id.to_s.strip
        return nil if existing_id.empty?

        patch_adopted_event(existing_id, gcal_event)
      end

      # Adoption search. Stamp match first (events inserted by
      # current code); the summary+start(+recurrence) match in a window
      # around the built start catches pre-stamp legacy events, including
      # the TTL-rescan case (#65) where the Firestore record was recreated
      # without cal_event_id years after the Google event was inserted.
      # A Google error from either list fails closed as a wrapped SyncError
      # (status carried for downstream mapping): falling through to insert
      # could duplicate a pre-stamp legacy event, which was inserted with a
      # server-assigned id and so can never trigger the deterministic-id
      # 409 backstop. "No events" is not an error -- an empty items list is
      # the success path that proceeds to insert -- and a 404 from the list
      # (e.g. calendar not found) is a genuine failure, not "no adoption
      # possible", so no error case degrades to nil.
      def find_existing_event(gcal_event, kind:, fingerprint:)
        find_by_fingerprint(fingerprint, kind) || find_by_summary_and_start(gcal_event)
      rescue Google::Apis::Error => e
        raise_sync_error(e)
      end

      def find_by_fingerprint(fingerprint, kind)
        items = list_items(private_extended_property: "fingerprint=#{fingerprint}",
                           max_results: LIST_MAX_RESULTS)
        items.find { |item| fingerprint_match?(item, fingerprint, kind) }
      end

      def fingerprint_match?(item, fingerprint, kind)
        return false if cancelled?(item)

        properties = item.extended_properties&.private
        return false unless properties.is_a?(Hash)
        return false unless properties["fingerprint"] == fingerprint

        item_kind = properties["kind"]
        item_kind.nil? || item_kind == kind
      end

      def find_by_summary_and_start(gcal_event)
        time_min, time_max = search_window(gcal_event.start)
        items = list_items(time_min: time_min, time_max: time_max,
                           time_zone: @calendar_timezone, max_results: LIST_MAX_RESULTS)
        items.find { |item| summary_start_match?(item, gcal_event) }
      end

      # Both builders always produce a start with a valid date or
      # date_time (they raise InvalidEventError otherwise), so the window
      # derivation needs no nil guards.
      def search_window(start)
        base_date = Date.iso8601(start.date || start.date_time[0, 10])

        ["#{(base_date - 1).iso8601}T00:00:00Z", "#{(base_date + 1).iso8601}T00:00:00Z"]
      end

      def summary_start_match?(item, gcal_event)
        return false if cancelled?(item)
        return false unless item.summary == gcal_event.summary
        return false unless start_match?(item.start, gcal_event.start)

        recurrence_match?(item.recurrence, gcal_event.recurrence)
      end

      # Compare wall-clock components: built date_times carry no offset,
      # Google returns offset-suffixed values in the calendar timezone
      # (requested via time_zone: on the list call), so the first 19
      # characters are the comparable local start.
      def start_match?(candidate_start, built_start)
        return false unless candidate_start

        if built_start.date
          candidate_start.date == built_start.date
        elsif built_start.date_time
          !candidate_start.date_time.nil? && candidate_start.date_time[0, 19] == built_start.date_time[0, 19]
        else
          false
        end
      end

      def recurrence_match?(candidate, built)
        Array(candidate).map { |rule| normalize_rrule(rule) } ==
          Array(built).map { |rule| normalize_rrule(rule) }
      end

      def normalize_rrule(rule)
        rule.to_s.split(";").map do |part|
          key, value = part.split("=", 2)
          value = value.split(",").sort.join(",") if key == "BYDAY" && value
          value ? "#{key}=#{value}" : part
        end.sort.join(";")
      end

      def cancelled?(item)
        item.status == "cancelled"
      end

      def list_items(**)
        items = []
        page_token = nil
        LIST_PAGE_LIMIT.times do
          page = @service.list_events(@calendar_id, **, page_token: page_token)
          items.concat(Array(page.items))
          page_token = page.next_page_token
          break if page_token.nil? || page_token.empty?
        end
        items
      end

      # Patch an adopted event with the freshly built payload. Returns nil
      # when the event vanished (404/410) or is a cancelled tombstone, so
      # callers fall through to insert; other Google errors are wrapped.
      def patch_adopted_event(existing_id, gcal_event)
        gcal_event.id = existing_id
        gcal_event.status = "confirmed"
        result = @service.patch_event(@calendar_id, existing_id, gcal_event)
        return nil if result.status == "cancelled"

        sync_result("updated", result, fallback_cal_event_id: existing_id)
      rescue Google::Apis::ClientError => e
        return nil if DETACHED_STATUS_CODES.include?(e.status_code)

        raise_sync_error(e)
      rescue Google::Apis::Error => e
        raise_sync_error(e)
      end

      def patch_existing_event(cal_event_id, gcal_event)
        result = @service.patch_event(@calendar_id, cal_event_id, gcal_event)
        sync_result("updated", result, fallback_cal_event_id: cal_event_id)
      rescue Google::Apis::ClientError => e
        return { sync_status: "detached", cal_event_id: cal_event_id } if DETACHED_STATUS_CODES.include?(e.status_code)

        raise_sync_error(e)
      rescue Google::Apis::Error => e
        raise_sync_error(e)
      end

      def sync_result(status, result, fallback_cal_event_id: nil)
        {
          sync_status: status,
          cal_event_id: result.id || fallback_cal_event_id,
          html_link: result.html_link
        }
      end

      # Finding #52: carry the Google status_code (nil when the Google
      # error carries none) so routes can map 401/400 precisely; message
      # format is unchanged. All Google::Apis::Error subclasses expose
      # status_code, and every wrap site passes one of those.
      def raise_sync_error(error)
        raise SyncError.new("Calendar sync failed: #{error.class}", status_code: error.status_code)
      end
    end
  end
end
