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

      def initialize(calendar_id: ENV.fetch("DEFAULT_CALENDAR_ID", "primary"),
                     calendar_timezone: ENV.fetch("CALENDAR_TIMEZONE", "Australia/Sydney"),
                     service: nil)
        @calendar_id = calendar_id
        @calendar_timezone = calendar_timezone
        @service = service || Google::Apis::CalendarV3::CalendarService.new
        @event_builder = EventBuilder.new(calendar_timezone: calendar_timezone)
        @routine_builder = RoutineBuilder.new(calendar_timezone: calendar_timezone)
      end

      def sync_event(event)
        data = event || {}
        gcal_event = @event_builder.build(data)
        cal_event_id = FieldLookup.non_empty_str(data, :cal_event_id)

        if cal_event_id
          patch_existing_event(cal_event_id, gcal_event)
        else
          insert_new_event(gcal_event)
        end
      end

      def sync_routine(routine)
        data = routine || {}
        gcal_event = @routine_builder.build(data)
        cal_event_id = FieldLookup.non_empty_str(data, :cal_event_id)

        if cal_event_id
          patch_existing_event(cal_event_id, gcal_event)
        else
          insert_new_event(gcal_event)
        end
      end

      private

      def insert_new_event(gcal_event)
        result = @service.insert_event(@calendar_id, gcal_event)
        {
          sync_status: "synced",
          cal_event_id: result.id,
          html_link: result.html_link
        }
      rescue Google::Apis::ClientError, Google::Apis::ServerError, Google::Apis::TransmissionError => e
        raise SyncError, "Calendar sync failed: #{e.class}"
      end

      def patch_existing_event(cal_event_id, gcal_event)
        result = @service.patch_event(@calendar_id, cal_event_id, gcal_event)
        {
          sync_status: "updated",
          cal_event_id: result.id || cal_event_id,
          html_link: result.html_link
        }
      rescue Google::Apis::ClientError => e
        return { sync_status: "detached", cal_event_id: cal_event_id } if DETACHED_STATUS_CODES.include?(e.status_code)

        raise SyncError, "Calendar sync failed: #{e.class}"
      rescue Google::Apis::ServerError, Google::Apis::TransmissionError => e
        raise SyncError, "Calendar sync failed: #{e.class}"
      end
    end
  end
end
