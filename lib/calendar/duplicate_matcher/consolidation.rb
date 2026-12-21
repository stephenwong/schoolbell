# frozen_string_literal: true

require_relative "../deduper"
require_relative "../field_lookup"
require_relative "fallback"

module SchoolBell
  module Calendar
    class DuplicateMatcher
      module DuplicateMatcherConsolidation
        private

        def consolidate_events(events)
          Array(events).each_with_object([]) do |item, groups|
            match_idx = groups.index { |existing| same_batch_event?(existing, item) }
            if match_idx
              groups[match_idx] = merge_event_items(groups[match_idx], item)
            else
              groups << attach_initial_mention(item)
            end
          end
        end

        def same_batch_event?(item_a, item_b)
          date_a = FieldLookup.non_empty_str(item_a, :start_date)
          date_b = FieldLookup.non_empty_str(item_b, :start_date)
          return false if date_a.nil? || date_a != date_b

          return true if Deduper.canonical_key(item_a) == Deduper.canonical_key(item_b)

          tokens_a = @fallback.normalize_title_tokens(FieldLookup.field(item_a, :title))
          tokens_b = @fallback.normalize_title_tokens(FieldLookup.field(item_b, :title))
          return true if @fallback.token_similarity(tokens_a, tokens_b) >= DuplicateMatcherFallback::HIGH_OVERLAP

          same_batch_quote?(item_a, item_b)
        end

        def same_batch_quote?(item_a, item_b)
          shared = @fallback.normalized_quotes(item_a) & @fallback.normalized_quotes(item_b)
          return false unless shared.any? { |q| q.split.size >= DuplicateMatcherFallback::MIN_QUOTE_TOKENS }

          years_a = @fallback.normalize_years(FieldLookup.field(item_a, :year_groups))
          years_b = @fallback.normalize_years(FieldLookup.field(item_b, :year_groups))
          return false if years_a.any? && years_b.any? && !years_a.intersect?(years_b)

          time_a = FieldLookup.non_empty_str(item_a, :start_time)
          time_b = FieldLookup.non_empty_str(item_b, :start_time)
          !(time_a && time_b && time_a != time_b)
        end

        def attach_initial_mention(item)
          quote = FieldLookup.non_empty_str(item, :source_quote)
          return item unless quote

          item.merge("mentions" => [build_mention(item, quote)])
        end

        def merge_event_items(target, incoming)
          merged = target.dup
          merge_blank_fields!(merged, incoming)
          merged["all_day"] = false if FieldLookup.non_empty_str(merged, "start_time")
          merged["source_quote"] = richer_quote(merged, incoming)
          years = union_year_groups(merged, incoming)
          merged["year_groups"] = years if years.any?
          merged["mentions"] = merge_mentions(merged, incoming)
          merged
        end

        def merge_blank_fields!(merged, incoming)
          %w[start_time end_time location action_required deadline section_name].each do |field|
            inc = FieldLookup.non_empty_str(incoming, field)
            merged[field] = inc if FieldLookup.non_empty_str(merged, field).nil? && inc
          end
          merge_end_date!(merged, incoming)
        end

        def merge_end_date!(merged, incoming)
          return unless FieldLookup.non_empty_str(merged, "end_date").nil?

          start_date = FieldLookup.non_empty_str(merged, "start_date")
          inc = FieldLookup.non_empty_str(incoming, "end_date")
          return unless start_date && inc && inc >= start_date

          merged["end_date"] = inc
        end

        def richer_quote(merged, incoming)
          cur_quote = FieldLookup.non_empty_str(merged, "source_quote")
          inc_quote = FieldLookup.non_empty_str(incoming, "source_quote")
          return inc_quote if inc_quote && (cur_quote.nil? || inc_quote.length > cur_quote.length)

          cur_quote
        end

        def union_year_groups(merged, incoming)
          FieldLookup.clean_list(
            Array(FieldLookup.field(merged, :year_groups)) + Array(FieldLookup.field(incoming, :year_groups))
          ).uniq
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
