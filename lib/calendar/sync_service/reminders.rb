# frozen_string_literal: true

require_relative "../care_reminder_builder"
require_relative "../reminder_builder"

module SchoolBell
  module Calendar
    class SyncService
      # Extra entries that SchoolBell takes out again: a to-do's reminder (BL-003)
      # and one to arrange care for a day off (BL-037). Each is only ever matched by
      # its own stamp, because removing it deletes it.
      module Reminders
        KIND = "reminder"
        CARE_KIND = "care_reminder"

        def add_reminder(record)
          gcal_event, fingerprint = reminder_payload(record)
          add_stamped(gcal_event, KIND, fingerprint)
        end

        # `care` has the first day off, the entry's title and the evening it comes.
        # The day is all it is matched by, because a public holiday has no event.
        def add_care_reminder(care)
          add_stamped(@care_reminder_builder.build(care), CARE_KIND, Digest::SHA256.hexdigest("care:#{care[:date]}"))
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

        def add_stamped(gcal_event, kind, fingerprint)
          stamp_extended_properties(gcal_event, kind: kind, fingerprint: fingerprint)
          adopt_reminder(gcal_event, kind, fingerprint) || insert_reminder(gcal_event, kind, fingerprint)
        end

        def adopt_reminder(gcal_event, kind, fingerprint)
          items = list_items(private_extended_property: "fingerprint=#{fingerprint}",
                             max_results: LIST_MAX_RESULTS)
          found = items.find do |item|
            !cancelled?(item) && item.dig("extendedProperties", "private")&.values_at("fingerprint", "kind") ==
              [fingerprint, kind]
          end
          found && patch_adopted_event(found["id"], gcal_event.dup)
        rescue CalendarClient::Error => e
          raise_sync_error(e)
        end

        def insert_reminder(gcal_event, kind, fingerprint)
          id = deterministic_event_id(kind, fingerprint)
          perform_insert(gcal_event.merge("id" => id), id)
        end
      end
    end
  end
end
