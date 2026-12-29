# frozen_string_literal: true

require "date"
require_relative "no_school"
require_relative "routine_days"

module SchoolBell
  # The next date of a fortnightly routine on each of its two alternating weeks, for
  # asking a parent which week it is on (BL-008). `rule` is the NoSchool rule.
  class FortnightChoice
    WEEKS = [0, 1].freeze

    def initialize(routine, rule, today: Date.today)
      @week = RoutineDays.new(routine).week
      # Any Monday of a week will do, because only odd or even counts.
      @dates = WEEKS.to_h do |week|
        monday = RoutineDays::FIRST_MONDAY + (7 * week)
        on_that_week = routine.merge(repeats: RoutineDays::FORTNIGHTLY, fortnight_from: monday.iso8601)
        [week, rule.skips_for(on_that_week, today: today).next_date(today)]
      end
    end

    def known? = !@week.nil?

    # Nil if nothing is left before the routine ends, or its week isn't known.
    def next_date = @dates[@week]

    # Known, with nothing left on either week.
    def over? = known? && @dates.values.none?

    # The weeks to offer, by their next date, earliest first.
    def others = @dates.except(@week).values.compact.sort
  end
end
