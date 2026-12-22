# frozen_string_literal: true

require "date"
require "google/apis/calendar_v3"
require "tzinfo"
require_relative "../validation_constants"
require_relative "event_builder"
require_relative "field_lookup"
require_relative "text_cleaner"
require_relative "wall_clock"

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
      TRANSPARENCY = "transparent"
      COLOR_ID = "2" # Google Calendar "Sage" green
      URL_PATTERN = EventBuilder::URL_PATTERN

      def initialize(calendar_timezone:, clock: -> { Time.now.utc })
        @calendar_timezone = calendar_timezone
        @clock = clock
      end

      def build(data)
        days = parse_days_of_week!(data)
        start_date = parse_start_date!(data)
        first_date = snap_to_weekday(start_date, days)
        end_date_str = FieldLookup.non_empty_str(data, :end_date)
        parsed_end = parse_end_date(end_date_str)
        if parsed_end && first_date > parsed_end
          raise InvalidEventError, "Routine end_date is before first occurrence: #{end_date_str}"
        end

        reminder_time = FieldLookup.non_empty_str(data, :reminder_time) || DEFAULT_REMINDER_TIME
        hour, minute = WallClock.parse_hour_minute(reminder_time)
        start_dt, end_dt = build_times(first_date, hour, minute)

        Google::Apis::CalendarV3::Event.new(
          summary: build_summary(data),
          description: build_description(data),
          start: start_dt,
          end: end_dt,
          recurrence: [build_rrule(days, parsed_end)],
          transparency: TRANSPARENCY,
          color_id: COLOR_ID,
          reminders: build_reminders(hour, minute)
        )
      end

      private

      def parse_start_date!(data)
        date_str = FieldLookup.non_empty_str(data, :start_date)
        return today_in_calendar_timezone if date_str.nil?

        WallClock.parse_iso_date!(date_str, error_message: "Routine start_date is invalid: #{date_str}")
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

      def build_times(first_date, hour, minute)
        [
          Google::Apis::CalendarV3::EventDateTime.new(
            date_time: WallClock.format(first_date, hour, minute),
            time_zone: @calendar_timezone
          ),
          Google::Apis::CalendarV3::EventDateTime.new(
            date_time: WallClock.format(first_date, hour, minute, offset_seconds: DURATION_SECONDS),
            time_zone: @calendar_timezone
          )
        ]
      end

      def parse_end_date(end_date_str)
        return nil if end_date_str.nil?

        WallClock.parse_iso_date!(end_date_str, error_message: "Routine end_date is invalid: #{end_date_str}")
      end

      def build_rrule(days, parsed_end)
        rule = "RRULE:FREQ=WEEKLY;BYDAY=#{days.join(",")}"
        return rule unless parsed_end

        until_utc = calendar_timezone.local_time(parsed_end.year, parsed_end.month, parsed_end.day, 23, 59, 59).utc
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
        names = matching_children(data).map { |child| child[:name] }.uniq
        return "#{title} (#{names.join(", ")})" if names.any?

        years = FieldLookup.clean_list(FieldLookup.field(data, :year_groups))
        years.empty? ? title : "#{title} (#{years.join(", ")})"
      end

      def build_description(data)
        lines = []
        children = matching_children(data)
        lines << "For: #{children.map { |child| for_line_entry(child) }.join(", ")}" if children.any?
        label = FieldLookup.non_empty_str(data, :effective_label)
        lines << label if label
        quote = TextCleaner.clean(FieldLookup.field(data, :source_quote))
        lines << "Source: \"#{quote}\"" unless quote.empty?
        lines.join("\n")
      end

      def for_line_entry(child)
        child[:year_group].empty? ? child[:name] : "#{child[:name]} (#{child[:year_group]})"
      end

      def matching_children(data)
        Array(FieldLookup.field(data, :matching_children)).filter_map do |child|
          next unless child.is_a?(Hash)

          name = TextCleaner.clean(child[:name] || child["name"])
          next if name.empty?

          { name: name, year_group: TextCleaner.clean(child[:year_group] || child["year_group"]) }
        end.uniq
      end
    end
  end
end
