# frozen_string_literal: true

require "google/apis/calendar_v3"
require_relative "event_builder"
require_relative "field_lookup"
require_relative "routine_builder"

module SchoolBell
  module Calendar
    class SyncError < StandardError; end

    class SyncService
      DETACHED_STATUS_CODES = [404, 410].freeze
      DEFAULT_DURATION_SECONDS = EventBuilder::DEFAULT_DURATION_SECONDS
      URL_PATTERN = EventBuilder::URL_PATTERN

      def initialize(calendar_id:, calendar_timezone:, service:)
        @calendar_id = calendar_id
        @calendar_timezone = calendar_timezone
        @service = service
        @event_builder = EventBuilder.new(calendar_timezone: calendar_timezone)
        @routine_builder = RoutineBuilder.new(calendar_timezone: calendar_timezone)
      end

      def sync_event(event)
        upsert(event, @event_builder)
      end

      def sync_routine(routine)
        upsert(routine, @routine_builder)
      end

      private

      def upsert(record, builder)
        data = record || {}
        gcal_event = builder.build(data)
        cal_event_id = FieldLookup.non_empty_str(data, :cal_event_id)

        if cal_event_id
          patch_existing_event(cal_event_id, gcal_event)
        else
          insert_new_event(gcal_event)
        end
      end

      def insert_new_event(gcal_event)
        result = @service.insert_event(@calendar_id, gcal_event)
        sync_result("synced", result)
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

      def raise_sync_error(error)
        raise SyncError, "Calendar sync failed: #{error.class}"
      end
    end
  end
end
