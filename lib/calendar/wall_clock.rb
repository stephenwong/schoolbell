# frozen_string_literal: true

require "date"

module SchoolBell
  module Calendar
    class InvalidEventError < StandardError; end

    module WallClock
      module_function

      def parse_hour_minute(time_str)
        parts = time_str.split(":")
        [parts[0].to_i, parts[1].to_i]
      end

      def format(date, hour, minute, offset_seconds: 0)
        wall_time = Time.utc(date.year, date.month, date.day, hour, minute, 0) + offset_seconds
        wall_time.strftime("%Y-%m-%dT%H:%M:00")
      end

      def parse_iso_date!(value, error_message:)
        Date.parse(value)
      rescue Date::Error, TypeError
        raise InvalidEventError, error_message
      end
    end
  end
end
