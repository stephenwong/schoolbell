# frozen_string_literal: true

require_relative "../../item_counts"
require_relative "../../prep_details"
require_relative "../../validation_constants"
require_relative "../route_params"
require_relative "sample_data"

module SchoolBell
  # The demo saves nothing. Instead each card carries what the visitor has done
  # to it so far (views/_demo_state.erb), and every button sends that back.
  # Otherwise each press would start again from the sample.
  module DemoPageState
    include DemoSampleData
    include RouteParams

    CARRIED_FIELDS = %i[
      title start_date end_date start_time end_time all_day year_groups location action_required deadline
      own_action no_school prep_notes prep_idea_used to_do_done_at days_of_week effective_label reminder_time
      evening_time runs_without_school repeats month_week fortnight_from status sync_status
    ].freeze
    ADDED = "demo_synced"
    SYNC_STATUSES = ["unsynced", ADDED].freeze
    TICKED = "demo_done"

    private

    def demo_events(req)
      load_demo_events.map do |event|
        with_review_flag(carried(req, event, ItemCounts::EVENT_STATUSES) { |fields| event_fields(fields) })
      end
    end

    # The tick and "Use this" aren't on the edit form, so they are carried beside it.
    def event_fields(fields)
      sanitize_notice_params(fields).merge("to_do_done_at" => (TICKED if fields["to_do_done_at"] == TICKED),
                                           "prep_idea_used" => fields["prep_idea_used"] == "1")
    end

    def demo_routines(req)
      load_demo_routines.map do |routine|
        carried(req, routine, ItemCounts::ROUTINE_STATUSES) { |fields| routine_fields(fields) }
      end
    end

    # The week of a fortnightly routine isn't on the edit form either.
    def routine_fields(fields)
      sanitize_routine_params(fields).merge("fortnight_from" => valid_iso_date(fields["fortnight_from"]))
    end

    def carried(req, sample, statuses)
      cards = req.params["demo"]
      fields = cards[sample[:id]] if cards.is_a?(Hash)
      return sample unless fields.is_a?(Hash)

      status, sync_status = fields.values_at("status", "sync_status")
      return sample unless statuses.include?(status) && SYNC_STATUSES.include?(sync_status)

      sample.merge(yield(fields).transform_keys(&:to_sym), status: status, sync_status: sync_status)
    end

    # Undo returns a card to where it was: added if it had been, as on the real pages.
    def undone(record, added:)
      record.merge(status: record[:sync_status] == ADDED ? added : "pending")
    end

    def with_review_flag(record)
      unsure = !record[:confidence].nil? && record[:confidence].to_f < ValidationConstants::REVIEW_THRESHOLD
      record.merge(needs_review: unsure && !%w[approved synced].include?(record[:status]))
    end
  end
end
