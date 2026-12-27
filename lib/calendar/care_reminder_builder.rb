# frozen_string_literal: true

require_relative "../days_off"
require_relative "text_cleaner"
require_relative "wall_clock"

module SchoolBell
  module Calendar
    # The short evening entry that says to arrange care for a day off (BL-037).
    class CareReminderBuilder
      MINUTES = 15

      def initialize(calendar_timezone:)
        @calendar_timezone = calendar_timezone
      end

      def build(care)
        day = Date.iso8601(care[:remind_on])
        first, last = [0, MINUTES * 60].map { |offset| time(day, offset) }
        {
          "summary" => TextCleaner.clean(care[:title]), "start" => first, "end" => last,
          "transparency" => "transparent",
          "reminders" => { "useDefault" => false, "overrides" => [{ "method" => "popup", "minutes" => 0 }] }
        }
      end

      private

      def time(day, offset)
        hour, minute = WallClock.parse_hour_minute(DaysOff::CARE_TIME)
        { "dateTime" => WallClock.format(day, hour, minute, offset_seconds: offset),
          "timeZone" => @calendar_timezone, "date" => nil }
      end
    end
  end
end
