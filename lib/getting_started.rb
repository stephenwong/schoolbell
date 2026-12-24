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

    # `notices` and `routines` are all of them, and decide the step. The visible
    # lists leave out what the family's hidden words hide (BL-043).
    # rubocop:disable-next Metrics/ParameterLists -- named lists, all of them and the visible ones
    def state(newsletters:, notices:, routines:, visible_notices: notices, visible_routines: routines,
              default_year_groups: [], today: Date.today)
      statuses = item_statuses(notices, routines)
      scanned = Array(newsletters).any? { |newsletter| status_of(newsletter) == "ok" }
      events, routine_counts = tab_counts(visible_notices, visible_routines, today,
                                          default_year_groups: default_year_groups)
      all_visible = pending_total(visible_notices, visible_routines, today)
      to_review = events[:pending] + routine_counts[:pending]

      { step: current_step(statuses, scanned), scanned: scanned,
        events_to_review: events[:pending], routines_to_review: routine_counts[:pending],
        added: events[:approved] + routine_counts[:synced],
        hidden_by_years: all_visible > to_review,
        hidden_by_filters: pending_total(notices, routines, today) > all_visible }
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

    # Upcoming items to review, in every year group.
    def pending_total(notices, routines, today)
      tab_counts(notices, routines, today, show_all: true).sum { |counts| counts[:pending] }
    end

    def status_of(record)
      YearGroups.symbolize_keys(record)[:status].to_s
    end

    class << self
      private :current_step, :item_statuses, :tab_counts, :pending_total, :status_of
    end
  end
end
