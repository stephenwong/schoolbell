# frozen_string_literal: true

require "date"
require_relative "no_school/routine_skips"
require_relative "no_school/titles"
require_relative "public_holidays"
require_relative "term_calendar"
require_relative "validation_constants"
require_relative "year_groups"

module SchoolBell
  # The one rule for days with no school (BL-037): the term table, public holidays,
  # the dates typed in Settings, and events that a parent ticked. It takes saved
  # records with symbol keys, and changes nothing.
  class NoSchool
    extend Titles

    # Google takes about 4,096 characters for the whole repeat list, which it
    # doesn't document (tested on 2026-12-27). This many stay under 4,000.
    MAX_SKIPS = 244

    LEFT_OUT_STATUSES = %w[skipped merged].freeze
    EVERYONE = [].freeze

    # Why there is no school. `kind` is :event, :typed, :public_holiday or
    # :holidays, and no year groups means everyone. `event` is nil for the others.
    Reason = Data.define(:kind, :label, :year_groups, :event) do
      def initialize(year_groups: EVERYONE, event: nil, **) = super

      def everyone? = year_groups.empty? || YearGroups.every_year?(year_groups)

      # Something that a parent added, rather than a built-in date.
      def from_parent? = %i[event typed].include?(kind)
    end

    class << self
      # A tick counts even before the event is added, or once it has been deleted
      # from Google Calendar.
      def counts?(event) = event[:no_school] == true && !left_out?(event)

      # The title suggests a day off, and nobody has said yes or no.
      def unanswered?(event) = event[:no_school].nil? && !left_out?(event) && suggested_by?(event[:title])

      # Adding an event to the calendar says yes for a parent who hasn't answered. A
      # later rename then changes nothing.
      def answer_once_added(event) = unanswered?(event) || event[:no_school]

      # The first and last day. Nil when it has no date. Midnight is the end of the
      # day before.
      def days_of(record)
        first, last = record.values_at(:start_date, :end_date).map { |iso| TermCalendar.parse_iso_date(iso) }
        last -= 1 if last && ends_at_midnight?(record)
        first && (first..[first, last].compact.max)
      end

      private

      def ends_at_midnight?(record)
        !record[:all_day] && !record[:start_time].to_s.strip.empty? &&
          record[:end_time].to_s == ValidationConstants::MIDNIGHT
      end

      def left_out?(event) = LEFT_OUT_STATUSES.include?(event[:status].to_s)
    end

    attr_reader :children

    # `events` is every event, even one that hidden words take off the pages,
    # because a tick was a parent's decision.
    def initialize(events:, dates:, children:)
      @children = children
      ticked = events.select { |event| self.class.counts?(event) }
      @entries = ticked.map { |event| entry(:event, event[:title], event) } +
                 dates.map { |typed| entry(:typed, typed[:label], typed) }
      @reasons = {}
    end

    def reasons_on(date)
      @reasons[date] ||= TermCalendar.weekday?(date) ? [*from_parents(date), *built_in(date)] : []
    end

    def skips_for(routine, today: Date.today) = RoutineSkips.new(self, routine, today)

    # Whether everyone that an item for these year groups is for has the day off.
    def off?(date, year_groups)
      reasons = reasons_on(date)
      return false if reasons.empty?
      return true if reasons.any?(&:everyone?)

      (years_of(year_groups) - YearGroups.years_covered(reasons.flat_map(&:year_groups))).empty?
    end

    private

    def entry(kind, label, record)
      days = self.class.days_of(record)
      [days, Reason.new(kind: kind, label: label, year_groups: Array(record[:year_groups]),
                        event: (record if kind == :event))]
    end

    def from_parents(date)
      @entries.filter_map { |days, reason| reason if days&.cover?(date) }
    end

    def built_in(date)
      holiday = PublicHolidays.name_on(date)
      [(Reason.new(kind: :public_holiday, label: holiday) if holiday),
       (Reason.new(kind: :holidays, label: "School holidays") unless TermCalendar.school_day?(date))].compact
    end

    # The years of the children it is for, or else its own. None means all seven.
    def years_of(year_groups)
      children = YearGroups.matching_children(@children, year_groups)
      return children.map { |child| child[:year_group] }.uniq if children.any?

      year_groups = Array(year_groups)
      year_groups.empty? ? YearGroups::PRIMARY_YEAR_GROUPS : YearGroups.years_covered(year_groups)
    end
  end
end
