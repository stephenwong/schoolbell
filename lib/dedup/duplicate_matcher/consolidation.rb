# frozen_string_literal: true

require_relative "../deduper"
require_relative "../../field_lookup"
require_relative "../../validation_constants"
require_relative "../../year_groups"
require_relative "fallback"

module SchoolBell
  module Dedup
    class DuplicateMatcher
      module DuplicateMatcherConsolidation
        EVENT_DETAILS = %w[start_time end_time location action_required deadline section_name prep_notes].freeze
        ROUTINE_TERM = %w[effective_label start_date end_date].freeze

        private

        # Sessions go first, so that a general mention can't become one of them.
        def consolidate_events(events)
          events = Array(events)
          sessions, others = events.each_with_index.partition do |item, _|
            events.any? { |other| another_batch_session?(item, other) }
          end
          groups = (sessions + others).each_with_object([]) do |(item, position), list|
            add_event_mention(list, item, position)
          end
          groups.sort_by(&:last).map(&:first)
        end

        # A general mention joins the first session it fits, but its year groups
        # don't say who goes to that one, unless no session names them.
        def add_event_mention(groups, item, position)
          fitting = groups.select { |event, _| same_batch_event?(event, item) }
          return groups << [attach_initial_mention(item), position] if fitting.empty?

          group = fitting.first
          if @fallback.several_sessions?(fitting.map(&:first))
            others = years_without_session(item, fitting.map(&:first))
            item = item.merge("year_groups" => year_groups_of(group.first) + others,
                              "listed_year_groups" => year_groups_of(item))
          end
          group.replace([merge_event_items(group.first, item), [group.last, position].min])
        end

        def same_batch_event?(event, item)
          same_batch_name?(event, item) do
            !Deduper.conflicting?(event, item) && !@fallback.different_event?(item, event) &&
              !another_years_note?(event, item)
          end
        end

        # A general mention that has taken in one year group's note has no room for another's.
        def another_years_note?(event, item)
          Deduper.year_conflict?({ "year_groups" => years_mentioned(event) }, item) &&
            %w[action_required deadline prep_notes].any? do |field|
              [event, item].filter_map { |mention| FieldLookup.non_empty_str(mention, field) }.uniq.size > 1
            end
        end

        def another_batch_session?(item_a, item_b)
          return true if same_batch_day?(item_a, item_b) && @fallback.only_similar_names?(item_a, item_b)

          same_batch_name?(item_a, item_b) { @fallback.separate_sessions?(item_a, item_b) }
        end

        # The block is asked first, because comparing names takes the longest.
        def same_batch_name?(item_a, item_b)
          return false unless same_batch_day?(item_a, item_b) && yield

          same_name?(item_a, item_b) || @fallback.shared_long_quote?(item_a, item_b)
        end

        def same_batch_day?(item_a, item_b)
          date = FieldLookup.non_empty_str(item_a, :start_date)
          !date.nil? && date == FieldLookup.non_empty_str(item_b, :start_date)
        end

        def same_name?(item_a, item_b)
          title_a, title_b = [item_a, item_b].map { |item| FieldLookup.field(item, :title) }
          plain = Deduper.normalize_title(title_a)
          return true if !plain.empty? && plain == Deduper.normalize_title(title_b)

          @fallback.same_title?(@fallback.normalize_title_tokens(title_a), @fallback.normalize_title_tokens(title_b))
        end

        # "Library Day" and "Library Days" are one routine, unless their days,
        # years or terms differ. "Band Practice" and "Senior Band Practice" are two.
        # A saved routine keeps its own mention, so that it still hears of new dates,
        # and another name joins that one.
        def consolidate_routines(routines, routine_index)
          names = build_routine_canonical_index(routine_index)
          items = Array(routines).group_by do |item|
            target = canonical_targets(item, :routine, names).first || same_id_target(item, :routine, routine_index)
            next :new unless target

            target[:status] == "skipped" ? :skipped : :saved
          end
          items.values_at(:skipped, :new).compact.flatten(1).each_with_object(items.fetch(:saved, [])) do |item, groups|
            same = groups.index { |routine| same_batch_routine?(routine, item) }
            same ? groups[same] = merge_routine_items(groups[same], item) : groups << item
          end
        end

        def same_batch_routine?(item_a, item_b)
          words_days_and_years = [item_a, item_b].map do |item|
            words = @fallback.normalize_title_tokens(FieldLookup.field(item, :title))
            [words.sort, *Deduper.routine_canonical_key(item).drop(1)]
          end
          words_days_and_years.uniq.one? && same_name?(item_a, item_b) &&
            ROUTINE_TERM.all? do |field|
              [item_a, item_b].filter_map { |item| FieldLookup.non_empty_str(item, field) }.uniq.size < 2
            end
        end

        def merge_routine_items(target, incoming)
          merged = target.dup
          (ROUTINE_TERM + ["source_quote"]).each { |field| fill_blank!(merged, incoming, field) }
          keep_review_mark!(merged, target, incoming, ROUTINE_TERM)
        end

        def attach_initial_mention(item)
          quote = FieldLookup.non_empty_str(item, :source_quote)
          return item unless quote

          item.merge("mentions" => [build_mention(item, quote)])
        end

        def merge_event_items(target, incoming)
          merged = target.dup
          (EVENT_DETAILS + ["prep_idea"]).each { |field| fill_blank!(merged, incoming, field) }
          merge_dates!(merged, incoming)
          merged["all_day"] = false if FieldLookup.non_empty_str(merged, "start_time")
          merged["source_quote"] = richer_quote(merged, incoming)
          merged["combined"] = [target, incoming].flat_map { |item| item["combined"] || [attach_initial_mention(item)] }
          merged["listed_year_groups"] = listed_years(merged) | listed_years(incoming)
          merged["year_groups"] = YearGroups.combine_mentions(year_groups_of(merged), year_groups_of(incoming))
          merged["mentions"] = merge_mentions(merged, incoming)
          keep_review_mark!(merged, target, incoming, EVENT_DETAILS + ["end_date"])
        end

        def fill_blank!(merged, incoming, field)
          inc = FieldLookup.non_empty_str(incoming, field)
          merged[field] = inc if FieldLookup.non_empty_str(merged, field).nil? && inc
        end

        # A single date in a list of dates may be the first of several days.
        def merge_dates!(merged, incoming)
          start_date, end_date = %w[start_date end_date].map { |field| FieldLookup.non_empty_str(merged, field) }
          inc = FieldLookup.non_empty_str(incoming, "end_date")
          merged["end_date"] = inc if start_date && inc && [nil, start_date].include?(end_date) && inc >= start_date
          same_day = [nil, start_date].include?(FieldLookup.non_empty_str(merged, "end_date"))
          times = %w[start_time end_time].map { |field| FieldLookup.non_empty_str(merged, field) }
          merged["end_time"] = nil if times.all? && ValidationConstants.clamp_end_time(*times, same_day: same_day).nil?
        end

        # A detail from a mention that the AI wasn't sure about still needs a look.
        def keep_review_mark!(merged, target, incoming, details)
          return merged unless FieldLookup.field(incoming, :needs_review) == true

          added = details.any? { |field| FieldLookup.field(merged, field) != FieldLookup.field(target, field) }
          merged["needs_review"] = true if added
          merged
        end

        def richer_quote(merged, incoming)
          cur_quote = FieldLookup.non_empty_str(merged, "source_quote")
          inc_quote = FieldLookup.non_empty_str(incoming, "source_quote")
          return inc_quote if inc_quote && (cur_quote.nil? || inc_quote.length > cur_quote.length)

          cur_quote
        end

        def year_groups_of(item)
          FieldLookup.clean_list(FieldLookup.field(item, :year_groups))
        end

        # Every label that the mentions gave, as written.
        def listed_years(item)
          FieldLookup.field(item, :listed_year_groups) || year_groups_of(item)
        end

        def merge_mentions(target, incoming)
          existing = Array(FieldLookup.field(target, :mentions))
          inc_quote = FieldLookup.non_empty_str(incoming, :source_quote)
          list = existing.dup
          list << build_mention(incoming, inc_quote) if inc_quote
          list.uniq { |m| Deduper.normalize_title(m[:quote] || m["quote"]) }.first(DuplicateMatcher::MAX_MENTIONS)
        end

        def build_mention(item, quote)
          {
            quote: quote,
            section_name: FieldLookup.non_empty_str(item, :section_name)
          }.compact
        end
      end
    end
  end
end
