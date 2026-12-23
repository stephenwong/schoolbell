# frozen_string_literal: true

require_relative "../field_lookup"
require_relative "text_cleaner"
require_relative "wall_clock"

module SchoolBell
  module Calendar
    # Shared matching-children labelling and end-date parsing for the
    # calendar builders (#57). The `||` fallback below is deliberate: a
    # symbol key holding nil/false falls through to the string key, which
    # diverges from FieldLookup.fetch semantics and is pinned by spec.
    module MatchingChildren
      private

      def matching_children(data)
        Array(FieldLookup.field(data, :matching_children)).filter_map do |child|
          next unless child.is_a?(Hash)

          name = TextCleaner.clean(child[:name] || child["name"])
          next if name.empty?

          { name: name, year_group: TextCleaner.clean(child[:year_group] || child["year_group"]) }
        end.uniq
      end

      def for_line_entry(child)
        child[:year_group].empty? ? child[:name] : "#{child[:name]} (#{child[:year_group]})"
      end

      def parse_end_date(end_date_str, label:)
        return nil if end_date_str.nil?

        WallClock.parse_iso_date!(end_date_str, error_message: "#{label} end_date is invalid: #{end_date_str}")
      end
    end
  end
end
