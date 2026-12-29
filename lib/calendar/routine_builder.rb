# frozen_string_literal: true

require "date"
require "tzinfo"
require_relative "../validation_constants"
require_relative "../field_lookup"
require_relative "../routine_days"
require_relative "errors"
require_relative "matching_children"
require_relative "text_cleaner"
require_relative "wall_clock"

module SchoolBell
  module Calendar
    class RoutineBuilder
      include MatchingChildren

      WEEKDAYS = ValidationConstants::WEEKDAYS
      DEFAULT_REMINDER_TIME = ValidationConstants::DEFAULT_REMINDER_TIME
      DURATION_SECONDS = 15 * 60
      MINUTES_PER_DAY = 24 * 60
      TRANSPARENCY = "transparent"
      COLOR_ID = "2" # Google Calendar "Sage" green

      def initialize(calendar_timezone:, clock: -> { Time.now.utc })
        @calendar_timezone = calendar_timezone
        @clock = clock
      end

      def build(data)
        codes = parse_days_of_week!(data)
        days = RoutineDays.new(data)
        raise UnsettledError, days.repeats unless days.settled?

        first_date = days.first_from(parse_start_date!(data))
        end_date_str = FieldLookup.non_empty_str(data, :end_date)
        parsed_end = parse_end_date(end_date_str, label: "Routine")
        if parsed_end && first_date > parsed_end
          raise InvalidEventError, "This routine has no dates before it ends. Edit its dates."
        end

        skips = parse_skip_dates(data)
        raise NothingLeftError if parsed_end && nothing_left?(first_date, parsed_end, days, skips)

        reminder_time = FieldLookup.non_empty_str(data, :reminder_time) || DEFAULT_REMINDER_TIME
        hour, minute = WallClock.parse_hour_minute(reminder_time)
        start_dt, end_dt = build_times(first_date, hour, minute)
        children = matching_children(data)

        event = {
          "summary" => build_summary(data, children),
          "start" => start_dt,
          "end" => end_dt,
          "recurrence" => [build_rrule(days, codes, parsed_end), *build_exdate(skips, hour, minute)],
          "transparency" => TRANSPARENCY,
          "colorId" => COLOR_ID,
          "reminders" => build_reminders((hour * 60) + minute, data)
        }
        # Always present (even when empty): on PATCH an omitted description
        # means "leave unchanged" in the Calendar API, while "" clears it —
        # matching the pre-REST payloads (ADR-022).
        event["description"] = build_description(data, children)
        event
      end

      private

      # A routine without a start date starts today. Updating its calendar entry
      # keeps an earlier start, or the weeks up to now would go from the calendar.
      def parse_start_date!(data)
        date_str = FieldLookup.non_empty_str(data, :start_date)
        if date_str
          return WallClock.parse_iso_date!(date_str, error_message: "Routine start_date is invalid: #{date_str}")
        end

        created_at = FieldLookup.field(data, :created_at) if FieldLookup.calendar_linked?(data)
        calendar_timezone.to_local(created_at || @clock.call).to_date
      end

      def calendar_timezone
        @calendar_timezone_object ||= TZInfo::Timezone.get(@calendar_timezone)
      rescue TZInfo::InvalidTimezoneIdentifier
        raise InvalidEventError, "Routine calendar timezone is invalid: #{@calendar_timezone}"
      end

      def parse_days_of_week!(data)
        days = Array(FieldLookup.field(data, :days_of_week)).map { |d| d.to_s.strip.upcase }.uniq
        if days.empty? || !days.all? { |d| WEEKDAYS.include?(d) }
          raise InvalidEventError, "Routine days_of_week must be a non-empty subset of #{WEEKDAYS.join(",")}"
        end

        days
      end

      # Clears any all-day date, because Google refuses an entry with both kinds.
      def build_times(first_date, hour, minute)
        [0, DURATION_SECONDS].map do |offset|
          {
            "dateTime" => WallClock.format(first_date, hour, minute, offset_seconds: offset),
            "timeZone" => @calendar_timezone,
            "date" => nil
          }
        end
      end

      # Google counts every second week from the week of the first date.
      def build_rrule(days, codes, parsed_end)
        rule = "RRULE:#{frequency(days)};BYDAY=#{days.month_week}#{codes.join(",")}"
        return rule unless parsed_end

        until_utc = calendar_timezone.local_time(parsed_end.year, parsed_end.month, parsed_end.day, 23, 59, 59).utc
        "#{rule};UNTIL=#{until_utc.strftime("%Y%m%dT%H%M%SZ")}"
      end

      def frequency(days)
        return "FREQ=MONTHLY" if days.monthly?

        days.fortnightly? ? "FREQ=WEEKLY;INTERVAL=2;WKST=MO" : "FREQ=WEEKLY"
      end

      # NoSchool works the days out (NoSchool#skips_for).
      def parse_skip_dates(data)
        Array(FieldLookup.field(data, :skip_dates)).map { |iso| Date.iso8601(iso) }
      end

      def nothing_left?(first_date, last_date, days, skips)
        days.between(first_date, last_date).all? { |date| skips.include?(date) }
      end

      # One line, because Google limits the length of the whole repeat list. It
      # skips nothing for a date without a time (tested on 2026-12-27).
      def build_exdate(skips, hour, minute)
        return [] if skips.empty?

        time = format("T%<hour>02d%<minute>02d00", hour: hour, minute: minute)
        ["EXDATE;TZID=#{@calendar_timezone}:#{skips.map { |date| date.strftime("%Y%m%d") + time }.join(",")}"]
      end

      # One at the routine's own time, and one the evening before unless it has none.
      def build_reminders(reminder_minutes, data)
        offsets = [0]
        evening = FieldLookup.non_empty_str(data, :evening_time) || ValidationConstants::DEFAULT_EVENING_TIME
        unless evening == ValidationConstants::NO_EVENING_REMINDER
          hour, minute = WallClock.parse_hour_minute(evening)
          offsets << (reminder_minutes + MINUTES_PER_DAY - ((hour * 60) + minute))
        end

        { "useDefault" => false,
          "overrides" => offsets.map { |minutes| { "method" => "popup", "minutes" => minutes } } }
      end

      def build_summary(data, children)
        title = FieldLookup.field(data, :title).to_s.strip
        names = children.map { |child| child[:name] }.uniq
        return "#{title} (#{names.join(", ")})" if names.any?

        years = FieldLookup.clean_list(FieldLookup.field(data, :year_groups))
        years.empty? ? title : "#{title} (#{years.join(", ")})"
      end

      def build_description(data, children)
        lines = []
        lines << "For: #{children.map { |child| for_line_entry(child) }.join(", ")}" if children.any?
        label = FieldLookup.non_empty_str(data, :effective_label)
        lines << label if label
        quote = TextCleaner.clean(FieldLookup.field(data, :source_quote))
        lines << "Source: \"#{quote}\"" unless quote.empty?
        lines.join("\n")
      end
    end
  end
end
