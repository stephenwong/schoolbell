# frozen_string_literal: true

require "date"
require_relative "field_lookup"
require_relative "term_calendar"
require_relative "validation_constants"

module SchoolBell
  # The one rule for the days a routine falls on: every week, every second week, or
  # one weekday of the month (BL-008). It leaves the routine's first and last day, and
  # days with no school, to its callers.
  class RoutineDays
    WEEKLY = "weekly"
    FORTNIGHTLY = "fortnightly"
    MONTHLY = "monthly"
    REPEATS = [WEEKLY, FORTNIGHTLY, MONTHLY].freeze
    LAST = -1
    MONTH_WEEKS = [1, 2, 3, 4, LAST].freeze
    # One set, because each means something only beside the others.
    PATTERN_FIELDS = %i[repeats month_week fortnight_from].freeze
    # Two fortnightly patterns are the same if their Mondays are an even number of
    # weeks from this one.
    FIRST_MONDAY = Date.new(2001, 1, 1)
    # Even a last Friday comes round within this many days.
    LONGEST_GAP = 35

    class << self
      def monday_of(date) = date - ((date.wday - 1) % 7)

      # Which of the two alternating weeks a date is in: 0 or 1.
      def alternate_week(date) = ((monday_of(date) - FIRST_MONDAY).to_i / 7) % 2

      # Nil unless it is one of the choices on the form.
      def month_week(value)
        week = value.to_s.strip
        week.to_i if MONTH_WEEKS.map(&:to_s).include?(week)
      end
    end

    attr_reader :repeats, :weekdays

    # Takes a saved, scanned or typed routine, with symbol or text keys.
    def initialize(routine)
      @weekdays = ValidationConstants::WEEKDAYS &
                  FieldLookup.clean_list(FieldLookup.field(routine, :days_of_week)).map(&:upcase)
      saved = FieldLookup.non_empty_str(routine, :repeats)
      @repeats = REPEATS.include?(saved) ? saved : WEEKLY
      @month_week = self.class.month_week(FieldLookup.field(routine, :month_week))
      monday = TermCalendar.parse_iso_date(FieldLookup.non_empty_str(routine, :fortnight_from))
      @week = self.class.alternate_week(monday) if monday
    end

    def weekly? = repeats == WEEKLY
    def fortnightly? = repeats == FORTNIGHTLY
    def monthly? = repeats == MONTHLY

    # First to fourth, or last. Only for a monthly routine.
    def month_week = (@month_week if monthly?)

    # Which alternating week a fortnightly routine is on, or nil if nobody has said.
    def week = (@week if fortnightly?)

    # False while a parent still has to say which week, or which weekday of the month.
    def settled?
      return !week.nil? if fortnightly?

      weekly? || (!month_week.nil? && weekdays.one?)
    end

    # For comparing. Leftovers from another choice, and which Monday it was, don't count.
    def pattern = [repeats, week || month_week]

    def on?(date)
      settled? && weekdays.include?(ValidationConstants::WDAY_TO_WEEKDAY[date.wday]) && on_week?(date)
    end

    def between(first, last) = (first..last).select { |date| on?(date) }

    def first_from(date) = (date..(date + LONGEST_GAP)).find { |day| on?(day) }

    private

    def on_week?(date)
      return self.class.alternate_week(date) == week if fortnightly?
      return true if weekly?

      month_week == LAST ? (date + 7).month != date.month : ((date.day - 1) / 7) + 1 == month_week
    end
  end
end
