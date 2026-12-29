# frozen_string_literal: true

require_relative "../field_lookup"
require_relative "../routine_days"
require_relative "../term_calendar"

module SchoolBell
  class NoSchool
    # The days that one routine skips, and how far ahead they were checked.
    class RoutineSkips
      # The end of the term table. Later years count as term time.
      LAST_DAY = Date.new(TermCalendar::NSW_TERMS.keys.max, 12, 31)

      # `upcoming` holds every day to skip from today on, even past Google's limit.
      attr_reader :upcoming

      def initialize(no_school, routine, today)
        @days = RoutineDays.new(routine)
        @first_day = first_day(routine, today)
        @last_day = [TermCalendar.parse_iso_date(routine[:end_date]), LAST_DAY].compact.min
        days_off = routine[:runs_without_school] ? [] : days_off(no_school, routine[:year_groups])
        @upcoming, @past = days_off.partition { |date| date >= today }
      end

      # What Google Calendar gets: the nearest days first, and past ones only where
      # there is room, because their reminders are over.
      def dates
        @dates ||= begin
          nearest = upcoming.first(MAX_SKIPS)
          @past.last(MAX_SKIPS - nearest.size) + nearest
        end
      end

      # The last day sent if some didn't fit, or else the last day checked.
      def covered_until
        upcoming.size > MAX_SKIPS ? dates.last : @last_day
      end

      # Whether the routine falls on this day at all.
      def falls_on?(date) = date.between?(@first_day, @last_day) && @days.on?(date)

      # The first day, from today on, that the routine is on and doesn't skip.
      def next_date(today)
        ([@first_day, today].max..@last_day).find { |date| @days.on?(date) && !upcoming.include?(date) }
      end

      private

      def days_off(no_school, year_groups)
        @days.between(@first_day, @last_day).select { |date| no_school.off?(date, year_groups) }
      end

      # As RoutineBuilder starts it.
      def first_day(routine, today)
        saved_at = routine[:created_at] if FieldLookup.calendar_linked?(routine)
        TermCalendar.parse_iso_date(routine[:start_date]) || saved_at&.getlocal&.to_date || today
      end
    end
  end
end
