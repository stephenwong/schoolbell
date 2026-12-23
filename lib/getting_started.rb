# frozen_string_literal: true

require "date"
require_relative "item_counts"
require_relative "year_groups"

module SchoolBell
  # Works out where a family is up to in the Getting started card (BL-034).
  # Steps follow all of the family's data; counts follow the saved year groups,
  # so they match the To review and Added tabs.
  module GettingStarted
    HANDLED_STATUSES = %w[approved synced skipped].freeze

    module_function

    def state(newsletters:, notices:, routines:, default_year_groups: [], today: Date.today)
      statuses = item_statuses(notices, routines)
      scanned = Array(newsletters).any? { |newsletter| status_of(newsletter) == "ok" }
      events, routine_counts = tab_counts(notices, routines, today, default_year_groups: default_year_groups)
      all_events, all_routines = tab_counts(notices, routines, today, show_all: true)
      to_review = events[:pending] + routine_counts[:pending]

      { step: current_step(statuses, scanned), scanned: scanned,
        events_to_review: events[:pending], routines_to_review: routine_counts[:pending],
        added: events[:approved] + routine_counts[:synced],
        hidden_by_years: all_events[:pending] + all_routines[:pending] > to_review }
    end

    # A family that has already added or skipped something is past step 1, even
    # if its only newsletter later fails a rescan.
    def current_step(statuses, scanned)
      return 3 if statuses.intersect?(HANDLED_STATUSES)

      scanned && statuses.any? ? 2 : 1
    end

    def item_statuses(notices, routines)
      (Array(notices) + Array(routines)).map { |item| status_of(item) } - ["merged"]
    end

    def tab_counts(notices, routines, today, **)
      [ItemCounts.notice_tab_counts(notices, today: today, **), ItemCounts.routine_tab_counts(routines, **)]
    end

    def status_of(record)
      YearGroups.symbolize_keys(record)[:status].to_s
    end

    class << self
      private :current_step, :item_statuses, :tab_counts, :status_of
    end
  end
end
