# frozen_string_literal: true

require_relative "../reminder_builder"

module SchoolBell
  module Calendar
    class SyncService
      # The reminder is a second calendar entry for an event (BL-003). It is
      # only ever matched by its own stamp, because removing it deletes it.
      module Reminders
        KIND = "reminder"

        def add_reminder(record)
          gcal_event, fingerprint = reminder_payload(record)
          adopt_reminder(gcal_event, fingerprint) || insert_reminder(gcal_event, fingerprint)
        end

        def update_reminder(record)
          gcal_event, = reminder_payload(record)
          result = patch_existing_event(record[:reminder_event_id], gcal_event)
          return result unless result[:sync_status] == "detached"

          add_reminder(record)
        end

        def remove_reminder(event_id)
          @client.delete_event(@calendar_id, event_id)
          nil
        rescue CalendarClient::Error => e
          raise_sync_error(e) unless DETACHED_STATUS_CODES.include?(e.status_code)

          confirm_calendar_opens
        end

        private

        def confirm_calendar_opens
          @client.list_events(@calendar_id, max_results: 1)
          nil
        rescue CalendarClient::Error => e
          raise_sync_error(e)
        end

        def reminder_payload(record)
          gcal_event = @reminder_builder.build(record)
          fingerprint = record_fingerprint(record, "event")
          stamp_extended_properties(gcal_event, kind: KIND, fingerprint: fingerprint)
          [gcal_event, fingerprint]
        end

        def adopt_reminder(gcal_event, fingerprint)
          items = list_items(private_extended_property: "fingerprint=#{fingerprint}",
                             max_results: LIST_MAX_RESULTS)
          found = items.find do |item|
            !cancelled?(item) && item.dig("extendedProperties", "private")&.values_at("fingerprint", "kind") ==
              [fingerprint, KIND]
          end
          found && patch_adopted_event(found["id"], gcal_event.dup)
        rescue CalendarClient::Error => e
          raise_sync_error(e)
        end

        def insert_reminder(gcal_event, fingerprint)
          id = deterministic_event_id(KIND, fingerprint)
          perform_insert(gcal_event.merge("id" => id), id)
        end
      end
    end
  end
end
