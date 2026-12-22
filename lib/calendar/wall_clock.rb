# frozen_string_literal: true

require "date"

module SchoolBell
  module Calendar
    class InvalidEventError < StandardError; end

    module WallClock
      module_function

      HOUR_MINUTE_REGEX = /\A(\d{1,2}):(\d{1,2})\z/

      def parse_hour_minute(time_str)
        match = HOUR_MINUTE_REGEX.match(time_str.to_s.strip)
        hour = match && match[1].to_i
        minute = match && match[2].to_i
        raise InvalidEventError, "Invalid time: #{time_str}" unless match && hour <= 23 && minute <= 59

        [hour, minute]
      end

      def format(date, hour, minute, offset_seconds: 0)
        wall_time = Time.utc(date.year, date.month, date.day, hour, minute, 0) + offset_seconds
        wall_time.strftime("%Y-%m-%dT%H:%M:00")
      end

      # Lenient-but-raising date parse: despite the name, this delegates to
      # Date.parse (accepting legacy formats such as "Oct 12 2026") rather
      # than strict ISO8601, and converts unparseable input to
      # InvalidEventError with the caller-supplied message. Do not tighten
      # to strict ISO without migrating legacy stored dates first.
      def parse_iso_date!(value, error_message:)
        Date.parse(value)
      rescue Date::Error, TypeError
        raise InvalidEventError, error_message
      end
    end
  end
end
