# frozen_string_literal: true

require_relative "routine_days"

module SchoolBell
  # The one place that puts how often a routine is on into words (BL-008).
  module RoutineWords
    DAY_NAMES = { "MO" => "Mon", "TU" => "Tue", "WE" => "Wed", "TH" => "Thu", "FR" => "Fri" }.freeze
    HOW_OFTEN = { RoutineDays::WEEKLY => "Weekly", RoutineDays::FORTNIGHTLY => "Fortnightly",
                  RoutineDays::MONTHLY => "Monthly" }.freeze
    MONTH_WEEKS = { 1 => "First", 2 => "Second", 3 => "Third", 4 => "Fourth", RoutineDays::LAST => "Last" }.freeze

    MONTH_TILES = { 1 => "1ST", 2 => "2ND", 3 => "3RD", 4 => "4TH", RoutineDays::LAST => "LAST" }.freeze

    module_function

    def how_often(routine) = HOW_OFTEN.fetch(RoutineDays.new(routine).repeats)

    # For a card's tile, which is too narrow for "Fortnightly".
    def tile(routine)
      days = RoutineDays.new(routine)
      return MONTH_TILES.fetch(days.month_week, "MONTH") if days.monthly?

      days.fortnightly? ? "2 WKS" : "WEEKLY"
    end

    # The days of a weekly routine, without "Every", where there is little room.
    def short_schedule(routine)
      RoutineDays.new(routine).weekly? ? schedule(routine)&.delete_prefix("Every ") : schedule(routine)
    end

    # Nil without any days. Give a block to join the days in another way.
    def schedule(routine, names: DAY_NAMES)
      days = RoutineDays.new(routine)
      return if days.weekdays.empty?

      listed = names.values_at(*days.weekdays)
      text = block_given? ? yield(listed) : listed.join(", ")
      return "Every #{"second " if days.fortnightly?}#{text}" unless days.monthly?

      days.settled? ? "#{MONTH_WEEKS.fetch(days.month_week)} #{text} of the month" : "Monthly on #{text}"
    end
  end
end
