# frozen_string_literal: true

require "date"

module SchoolBell
  module Calendar
    class SyncService
      module AdoptionSearch
        SEARCH_WINDOW_DAYS = 1
        WALL_CLOCK_PREFIX_LEN = 19

        private

        def adopt_existing_event(gcal_event, kind:, fingerprint:)
          existing = find_existing_event(gcal_event, kind: kind, fingerprint: fingerprint)
          return nil unless existing

          existing_id = existing["id"].to_s.strip
          return nil if existing_id.empty?

          patch_adopted_event(existing_id, gcal_event)
        end

        # Adoption search. Stamp match first (events inserted by
        # current code); the summary+start(+recurrence) match in a window
        # around the built start catches pre-stamp legacy events, including
        # the TTL-rescan case (#65) where the Firestore record was recreated
        # without cal_event_id years after the Google event was inserted.
        # A Calendar error from either list fails closed as a wrapped SyncError
        # (status carried for downstream mapping): falling through to insert
        # could duplicate a pre-stamp legacy event, which was inserted with a
        # server-assigned id and so can never trigger the deterministic-id
        # 409 backstop. "No events" is not an error -- an empty items list is
        # the success path that proceeds to insert -- and a 404 from the list
        # (e.g. calendar not found) is a genuine failure, not "no adoption
        # possible", so no error case degrades to nil.
        def find_existing_event(gcal_event, kind:, fingerprint:)
          find_by_fingerprint(fingerprint, kind) || find_by_summary_and_start(gcal_event)
        rescue CalendarClient::Error => e
          raise_sync_error(e)
        end

        def find_by_fingerprint(fingerprint, kind)
          items = list_items(private_extended_property: "fingerprint=#{fingerprint}",
                             max_results: LIST_MAX_RESULTS)
          items.find { |item| fingerprint_match?(item, fingerprint, kind) }
        end

        def fingerprint_match?(item, fingerprint, kind)
          return false if cancelled?(item)

          properties = item["extendedProperties"]&.dig("private")
          return false unless properties.is_a?(Hash)
          return false unless properties["fingerprint"] == fingerprint

          item_kind = properties["kind"]
          item_kind.nil? || item_kind == kind
        end

        def find_by_summary_and_start(gcal_event)
          time_min, time_max = search_window(gcal_event["start"])
          items = list_items(time_min: time_min, time_max: time_max,
                             time_zone: @calendar_timezone, max_results: LIST_MAX_RESULTS)
          items.find { |item| summary_start_match?(item, gcal_event) }
        end

        # Both builders always produce a start with a valid date or
        # dateTime (they raise InvalidEventError otherwise), so the window
        # derivation needs no nil guards.
        def search_window(start)
          base_date = Date.iso8601(start["date"] || start["dateTime"][0, 10])

          ["#{(base_date - SEARCH_WINDOW_DAYS).iso8601}T00:00:00Z",
           "#{(base_date + SEARCH_WINDOW_DAYS).iso8601}T00:00:00Z"]
        end

        def summary_start_match?(item, gcal_event)
          return false if cancelled?(item)
          return false if stamped_for_another_record?(item, gcal_event)
          return false unless item["summary"] == gcal_event["summary"]
          return false unless start_match?(item["start"], gcal_event["start"])

          recurrence_match?(item["recurrence"], gcal_event["recurrence"])
        end

        def stamped_for_another_record?(item, gcal_event)
          theirs, ours = [item, gcal_event].map { |event| event.dig("extendedProperties", "private") || {} }
          %w[fingerprint kind].any? { |key| !theirs[key].nil? && theirs[key] != ours[key] }
        end

        # Compare wall-clock components: built dateTimes carry no offset,
        # Google returns offset-suffixed values in the calendar timezone
        # (requested via time_zone: on the list call), so the first 19
        # characters are the comparable local start.
        def start_match?(candidate_start, built_start)
          return false unless candidate_start

          if built_start["date"]
            candidate_start["date"] == built_start["date"]
          elsif built_start["dateTime"]
            !candidate_start["dateTime"].nil? &&
              candidate_start["dateTime"][0, WALL_CLOCK_PREFIX_LEN] ==
                built_start["dateTime"][0, WALL_CLOCK_PREFIX_LEN]
          else
            false
          end
        end

        # Skipped days can differ, and Google lists them before the rule.
        def recurrence_match?(candidate, built)
          repeat_rules(candidate) == repeat_rules(built)
        end

        def repeat_rules(recurrence)
          rules = Array(recurrence).map(&:to_s).reject { |line| line.start_with?("EXDATE") }
          rules.map { |rule| normalize_rrule(rule) }
        end

        def normalize_rrule(rule)
          rule.to_s.split(";").map do |part|
            key, value = part.split("=", 2)
            value = value.split(",").sort.join(",") if key == "BYDAY" && value
            value ? "#{key}=#{value}" : part
          end.sort.join(";")
        end

        def cancelled?(item)
          item["status"] == "cancelled"
        end

        def list_items(**)
          items = []
          page_token = nil
          LIST_PAGE_LIMIT.times do
            page = @client.list_events(@calendar_id, **, page_token: page_token)
            items.concat(Array(page["items"]))
            page_token = page["nextPageToken"]
            break if page_token.nil? || page_token.empty?
          end
          items
        end
      end
    end
  end
end
