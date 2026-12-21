# frozen_string_literal: true

require_relative "../year_groups"

module SchoolBell
  module CalendarSyncAction
    private

    # Ephemeral enrichment for the calendar builders; records with no matching
    # child are passed through unchanged so builder output stays year-based.
    def with_matching_children(record)
      matches = YearGroups.matching_children(deps[:repo].get_children, record[:year_groups])
      matches.empty? ? record : record.merge(matching_children: matches)
    end

    def calendar_linked?(record)
      record[:cal_event_id].to_s.strip != "" && record[:sync_status] != "detached"
    end

    def with_calendar_sync(record)
      yield build_sync_service_for(current_sub)
    rescue Calendar::InvalidEventError => e
      calendar_sync_error(record, 422, e.message)
    rescue Auth::InvalidGrantError, Auth::InsufficientScopeError, Auth::DecryptionError
      calendar_sync_error(record, 401, "Google Calendar authorization expired. Please reconnect.")
    rescue Auth::OAuthError, Calendar::SyncError => e
      deps[:logger].warn(event: "calendar_sync_failed", message: e.message, error_class: e.class.name)
      calendar_sync_error(record, 502, "Could not sync to Google Calendar. Please try again.")
    end

    def calendar_sync_error(notice, status, message)
      response.status = status
      notice.merge(sync_error: message, sync_reconsent: status == 401)
    end

    def persist_sync_result(record, result, success_status:)
      updates = if result[:sync_status] == "detached"
                  { sync_status: "detached" }
                else
                  { status: success_status, cal_event_id: result[:cal_event_id], sync_status: result[:sync_status] }
                end
      yield(record[:fingerprint], updates)
    end
  end
end
