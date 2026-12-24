# frozen_string_literal: true

require_relative "../dedup_policy"
require_relative "../deduper"
require_relative "../../field_lookup"
require_relative "../../year_groups"

module SchoolBell
  module Dedup
    # Decides when two events that look alike must not be merged, because people
    # can't split a card again.
    module DifferentEvents
      # A merge would lose something, so a person decides, however alike they look.
      def different_event?(item, saved)
        Deduper.moved?(item, saved) || Deduper.called_off?(item, saved) || off_for_fewer_years?(saved, item) ||
          another_session?(item, saved) ||
          Array(saved[:matched_items]).any? { |matched| only_similar_names?(item, matched) }
      end

      # "Swimming Carnival Cancelled" for Year 3 doesn't say that it is off for the others.
      def off_for_fewer_years?(news, event)
        years, all_years = [news, event].map { |item| Deduper.named_years(item) }
        Deduper.called_off?(news, event) && YearGroups.combine_mentions(years, all_years) != years
      end

      # "Library" and "School Hall" are two places. "The Hall" may be the school hall.
      def places_differ?(item_a, item_b)
        each_has_own_word?(*[item_a, item_b].map { |item| normalize_title_tokens(FieldLookup.field(item, :location)) })
      end

      # True when merging would lose a session: the saved event, or an item already
      # matched to it, is for other children in another place, or at another time.
      def another_session?(item, saved)
        another_room?(item, saved) ||
          Array(saved[:matched_items]).any? { |matched| separate_sessions?(item, matched) }
      end

      # Two events can have the same name and date, such as a morning and an
      # afternoon session.
      def same_session?(item, saved)
        !Deduper.conflicting?(item, saved) && !another_session?(item, saved)
      end

      def separate_sessions?(item_a, item_b)
        Deduper.time_conflict?(item_a, item_b) || another_room?(item_a, item_b)
      end

      # Two year groups' own notes about one event aren't two sessions.
      def several_sessions?(events)
        events.combination(2).any? { |pair| separate_sessions?(*pair) || only_similar_names?(*pair) }
      end

      # An event for every child may have taken its place from one year group's
      # mention, so it isn't merged with another year group somewhere else.
      def another_room?(item_a, item_b)
        Deduper.other_children?(item_a, item_b) && places_differ?(item_a, item_b)
      end

      # "Boys Gala Day" and "Girls Gala Day" are two events, even when each could
      # be the "Gala Day" in a list of dates.
      def only_similar_names?(item_a, item_b)
        names = [item_a, item_b].map { |item| normalize_title_tokens(FieldLookup.field(item, :title)) }
        token_similarity(*names) >= DedupPolicy::MED_OVERLAP && each_has_own_word?(*names)
      end

      private

      def each_has_own_word?(tokens_a, tokens_b)
        (tokens_a - tokens_b).any? && (tokens_b - tokens_a).any?
      end
    end
  end
end
