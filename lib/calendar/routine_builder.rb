# frozen_string_literal: true

require "date"
require "google/apis/calendar_v3"
require "tzinfo"
require_relative "../validation_constants"
require_relative "event_builder"
require_relative "field_lookup"
require_relative "text_cleaner"

module SchoolBell
  module Calendar
    class RoutineBuilder
      WEEKDAYS = ValidationConstants::WEEKDAYS
      WEEKDAY_TO_WDAY = ValidationConstants::WEEKDAY_TO_WDAY
      DEFAULT_REMINDER_TIME = ValidationConstants::DEFAULT_REMINDER_TIME
      DURATION_SECONDS = 15 * 60
      NIGHT_BEFORE_HOUR = 19
      NIGHT_BEFORE_MINUTE = 30
      MINUTES_PER_DAY = 24 * 60
      URL_PATTERN = EventBuilder::URL_PATTERN

      def initialize(calendar_timezone:, clock: -> { Time.now.utc })
        @calendar_timezone = calendar_timezone
        @clock = clock
      end

      def build(data)
        days = parse_days_of_week!(data)
        start_date = parse_start_date!(data)
        first_date = snap_to_weekday(start_date, days)
        reminder_time = FieldLookup.non_empty_str(data, :reminder_time) || DEFAULT_REMINDER_TIME
        hour, minute = parse_hour_minute(reminder_time)
        start_dt, end_dt = build_times(first_date, hour, minute)

        Google::Apis::CalendarV3::Event.new(
          summary: build_summary(data),
          description: build_description(data),
          start: start_dt,
          end: end_dt,
          recurrence: [build_rrule(days, FieldLookup.non_empty_str(data, :end_date))],
          transparency: "transparent",
          color_id: "2",
          reminders: build_reminders(hour, minute)
        )
      end

      private

      def parse_start_date!(data)
        date_str = FieldLookup.non_empty_str(data, :start_date)
        return today_in_calendar_timezone if date_str.nil?

        Date.parse(date_str)
      rescue Date::Error, TypeError
        raise InvalidEventError, "Routine start_date is invalid: #{date_str}"
      end

      def calendar_timezone
        @calendar_timezone_object ||= TZInfo::Timezone.get(@calendar_timezone)
      rescue TZInfo::InvalidTimezoneIdentifier
        raise InvalidEventError, "Routine calendar timezone is invalid: #{@calendar_timezone}"
      end

      def today_in_calendar_timezone
        calendar_timezone.to_local(@clock.call).to_date
      end

      def parse_days_of_week!(data)
        days = Array(FieldLookup.field(data, :days_of_week)).map { |d| d.to_s.strip.upcase }.uniq
        if days.empty? || !days.all? { |d| WEEKDAYS.include?(d) }
          raise InvalidEventError, "Routine days_of_week must be a non-empty subset of #{WEEKDAYS.join(",")}"
        end

        days
      end

      def snap_to_weekday(start_date, days)
        target_wdays = days.map { |d| WEEKDAY_TO_WDAY.fetch(d) }
        date = start_date
        date += 1 until target_wdays.include?(date.wday)
        date
      end

      def parse_hour_minute(time_str)
        parts = time_str.split(":")
        [parts[0].to_i, parts[1].to_i]
      end

      def build_times(first_date, hour, minute)
        start_wall = Time.utc(first_date.year, first_date.month, first_date.day, hour, minute, 0)
        end_wall = start_wall + DURATION_SECONDS
        [
          Google::Apis::CalendarV3::EventDateTime.new(
            date_time: start_wall.strftime("%Y-%m-%dT%H:%M:00"),
            time_zone: @calendar_timezone
          ),
          Google::Apis::CalendarV3::EventDateTime.new(
            date_time: end_wall.strftime("%Y-%m-%dT%H:%M:00"),
            time_zone: @calendar_timezone
          )
        ]
      end

      def build_rrule(days, end_date_str)
        rule = "RRULE:FREQ=WEEKLY;BYDAY=#{days.join(",")}"
        return rule unless end_date_str

        begin
          parsed = Date.parse(end_date_str)
        rescue Date::Error, TypeError
          raise InvalidEventError, "Routine end_date is invalid: #{end_date_str}"
        end
        until_utc = calendar_timezone.local_time(parsed.year, parsed.month, parsed.day, 23, 59, 59).utc
        "#{rule};UNTIL=#{until_utc.strftime("%Y%m%dT%H%M%SZ")}"
      end

      def build_reminders(hour, minute)
        reminder_minutes = (hour * 60) + minute
        night_before_minutes = (NIGHT_BEFORE_HOUR * 60) + NIGHT_BEFORE_MINUTE
        offset_minutes = reminder_minutes + (MINUTES_PER_DAY - night_before_minutes)

        Google::Apis::CalendarV3::Event::Reminders.new(
          use_default: false,
          overrides: [
            Google::Apis::CalendarV3::EventReminder.new(reminder_method: "popup", minutes: 0),
            Google::Apis::CalendarV3::EventReminder.new(reminder_method: "popup", minutes: offset_minutes)
          ]
        )
      end

      def build_summary(data)
        title = FieldLookup.field(data, :title).to_s.strip
        years = Array(FieldLookup.field(data, :year_groups)).map { |y| y.to_s.strip }.reject(&:empty?)
        years.empty? ? title : "#{title} (#{years.join(", ")})"
      end

      def build_description(data)
        lines = []
        label = FieldLookup.non_empty_str(data, :effective_label)
        lines << label if label
        quote = TextCleaner.clean(FieldLookup.field(data, :source_quote))
        lines << "Source: \"#{quote}\"" unless quote.empty?
        lines.join("\n")
      end
    end
  end
end
