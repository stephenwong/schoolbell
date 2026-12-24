# frozen_string_literal: true

require_relative "../hash_helpers"
require_relative "detail_dates"

module SchoolBell
  module Store
    module Notice
      # When two events that say different things are merged, the kept event's details
      # were chosen. Remembers which ones, so that a repeat of the other event can't
      # undo the choice.
      module OverruledDetails
        extend HashHelpers

        module_function

        # The details where the two events differed, so the kept one's were chosen. A
        # repeat of the merged event may still correct the others.
        def between(merged, kept)
          merged = DetailDates.without_same_day_end(merged)
          fields = DetailDates::FIELDS.select do |field|
            said?(merged[field]) && said?(kept[field]) && ![true, kept[field]].include?(merged[field])
          end
          fields.map(&:to_s)
        end

        # A mention of an event that was merged into the kept one, without what it
        # can't change: the overruled details, another start time, and what the same
        # newsletter says about the kept event itself (`own`). `overruled` is nil for
        # an event that was merged before those were remembered.
        def without(mention, kept, overruled, own)
          own = DetailDates.without_same_day_end(own)
          fields = DetailDates::FIELDS.select do |field|
            next false if blank_value?(kept[field])

            Array(overruled).include?(field.to_s) || (field == :start_time && mention[field] != kept[field]) ||
              said?(own[field])
          end
          DetailDates.without(mention, kept, fields)
        end
      end
    end
  end
end
