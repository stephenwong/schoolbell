# frozen_string_literal: true

require "date"

module SchoolBell
  class DaysOff
    # Days off in a row, for one reason. `event` is the one that gives the reason, if
    # it is on the page. `reminder` is the saved one, and `remind_on` the evening that
    # a new one would come, or nil when it is too late. `print_label` is for what
    # leaves the page.
    Run = Data.define(:first, :last, :label, :print_label, :who, :names, :event, :unanswered, :reminder, :remind_on) do
      def initialize(event: nil, unanswered: false, reminder: nil, remind_on: nil, **) = super

      def cover?(date) = date.between?(first, last)

      def title = label.empty? ? "No school" : label

      # The calendar entry's own words, which stay as they were when it was added.
      def care_title
        days = [first, last].uniq.map { |date| date.strftime("%a %-d %B") }.join(" to ")
        "Arrange care: #{title}, #{days}#{" (#{names.join(", ")})" if names.any?}"
      end
    end
  end
end
