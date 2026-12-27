# frozen_string_literal: true

module SchoolBell
  module TermCalendar
    # Which days children are at school. Pupil-free days and public holidays
    # inside a term still count, because the table doesn't have them.
    module SchoolDays
      # A year outside the table counts as term time, or every routine would
      # vanish once the table runs out.
      def school_day?(date)
        return false unless weekday?(date)

        terms = NSW_TERMS[date.year]
        terms.nil? || terms.any? { |term| date.between?(term[:children_start], term[:finish]) }
      end

      # The first school day on or after a date. Nil when the table doesn't have
      # the term it is in.
      def next_school_day(date)
        NSW_TERMS.values.flatten.each do |term|
          day = [date, term[:children_start]].max
          day += 1 until weekday?(day)
          return day if day <= term[:finish]
        end
        nil
      end

      def weekday?(date) = date.wday.between?(1, 5)
    end
  end
end
