# frozen_string_literal: true

require_relative "../auth/errors"
require_relative "../calendar/errors"
require_relative "../field_lookup"
require_relative "../year_groups"
require_relative "request_records"

module SchoolBell
  module CalendarSyncAction
    include RequestRecords

    CALENDAR_AUTH_EXPIRED_MESSAGE = "Google Calendar authorization expired. Please reconnect."

    private

    # Ephemeral enrichment for the calendar builders; records with no matching
    # child are passed through unchanged so builder output stays year-based.
    def with_matching_children(record)
      year_groups = record.is_a?(Hash) ? record.transform_keys(&:to_sym)[:year_groups] : record[:year_groups]
      matches = YearGroups.matching_children(family_settings.children, year_groups)
      matches.empty? ? record : record.merge(matching_children: matches)
    end

    def calendar_linked?(record)
      FieldLookup.calendar_linked?(record)
    end

    # Back to To review when its calendar entry is missing or has old dates.
    def restored_routine_status(routine)
      calendar_linked?(routine) && routine[:sync_status] != "unsynced" ? "synced" : "pending"
    end

    # The block saves the result. If the record was deleted while Google was
    # answering, it saves the record again, because Google Calendar now has it.
    def sync_record_to_calendar(record, sync_method:, success_status:, &persist_block)
      with_calendar_sync(record) do |sync_service|
        payload = record[:sync_status] == "detached" ? record.merge(cal_event_id: nil) : record
        result = sync_service.public_send(sync_method, with_matching_children(payload))
        persist_sync_result(record, result, success_status: success_status) do |fingerprint, updates|
          persist_block.call(fingerprint, updates)
        end
      end
    end

    def with_calendar_sync(record)
      yield build_sync_service_for(current_sub)
    rescue Calendar::InvalidEventError => e
      calendar_sync_error(record, 422, e.message)
    rescue Auth::InvalidGrantError, Auth::InsufficientScopeError, Auth::DecryptionError
      calendar_sync_error(record, 401, CALENDAR_AUTH_EXPIRED_MESSAGE)
    rescue Calendar::SyncError => e
      status_code = e.respond_to?(:status_code) ? e.status_code : nil
      deps[:logger].warn(event: "calendar_sync_failed", message: e.message, error_class: e.class.name,
                         status_code: status_code)
      sync_error_response(record, status_code)
    rescue Auth::OAuthError => e
      deps[:logger].warn(event: "calendar_sync_failed", message: e.message, error_class: e.class.name)
      calendar_sync_error(record, 502, "Could not sync to Google Calendar. Please try again.")
    end

    def sync_error_response(record, status_code)
      case status_code
      when 401
        calendar_sync_error(record, 401, CALENDAR_AUTH_EXPIRED_MESSAGE)
      when 400
        calendar_sync_error(record, 422,
                            "Google Calendar rejected this event. Please check its details and try again.")
      else
        calendar_sync_error(record, 502, "Could not sync to Google Calendar. Please try again.")
      end
    end

    def calendar_sync_error(record, status, message)
      response.status = status
      record.merge(sync_error: message, sync_reconsent: status == 401)
    end

    def persist_sync_result(record, result, success_status:)
      updates = if result[:sync_status] == "detached"
                  { sync_status: "detached" }
                else
                  { status: success_status, cal_event_id: result[:cal_event_id], sync_status: result[:sync_status] }
                end
      yield(record[:fingerprint], updates)
    rescue StandardError => e
      deps[:logger].error(
        event: "calendar_sync_persist_failed",
        message: e.message,
        error_class: e.class.name,
        fingerprint: record[:fingerprint],
        cal_event_id: result&.dig(:cal_event_id)
      )
      raise
    end
  end
end
