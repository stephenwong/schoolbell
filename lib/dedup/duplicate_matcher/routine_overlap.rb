# frozen_string_literal: true

require_relative "../dedup_policy"
require_relative "../deduper"
require_relative "../../field_lookup"

module SchoolBell
  module Dedup
    # Decides when an event only reminds families of a weekly routine. Such an
    # event is left out, and nobody can bring it back, so any news is kept.
    module RoutineOverlap
      WEEKDAY_CODES = %w[SU MO TU WE TH FR SA].freeze
      # A reminder may add these to the routine's name.
      REMINDER_WORDS = /\A(?:this|next|each|every|weekly|today|tomorrow
                           |(?:sun|mon|tues|wednes|thurs|fri|satur)days?)\z/x
      # These make it news: "No Band Practice", "Library Day Moved to Friday".
      NEWS_WORDS = /\A(?:no|not|wont|new|first|last|final|extra|instead|off|(?:mov|chang|replac|resum)(?:es?|ed|ing)
                       |(?:cancel|postpon|reschedul|suspen|relocat|paus|swap|start|begin|return|finish)\w*
                       |clos(?:ed|es|ing|ure)|end(?:s|ed|ing)?)\z/x

      # Says so even when the AI takes the event for the routine.
      def routine_news?(event, routine)
        event_words, routine_words = [event, routine].map { |item| Deduper.words(FieldLookup.field(item, :title)) }
        (event_words - routine_words).any?(NEWS_WORDS)
      end

      private

      # A reminder has no time, place or due date of its own, and isn't for something annual.
      def reminder?(event)
        %i[start_time location deadline].none? { |field| FieldLookup.non_empty_str(event, field) } &&
          !FieldLookup.field(event, :title).to_s.match?(/\bannual\b/i)
      end

      # A Year 3 routine doesn't tell the other years about an event for everyone.
      def covers_years?(routine, event)
        years = Deduper.named_years(routine)
        event_years = Deduper.normalized_year_set(event)
        years.empty? || (event_years.any? && (event_years - years).empty?)
      end

      # The routine that an event reminds of, and how alike the names are.
      def routine_reminded_by(event, routines)
        return unless reminder?(event)

        date = FieldLookup.non_empty_str(event, :start_date)
        words = routine_name(event)
        best_routine_overlap(event, routines.select do |routine|
          Deduper.running_on?(routine, date) && (words - routine_name(routine)).empty? && covers_years?(routine, event)
        end)
      end

      # Of two routines with the same name, the one for the same years comes first.
      def best_routine_overlap(item, routines)
        days = extract_item_days(item)
        name = routine_name(item)
        matches = DedupPolicy.approved_first_ordered(routines).filter_map do |routine|
          other_name = routine_name(routine)
          next unless days_overlap?(days, routine[:days_of_week]) && !Deduper.year_conflict?(item, routine) &&
                      same_title?(name, other_name)

          [routine, token_similarity(name, other_name)]
        end
        matches.max_by { |routine, score| [score, same_years?(item, routine) ? 1 : 0] }
      end

      def same_years?(item, routine)
        Deduper.named_years(item) == Deduper.named_years(routine)
      end

      # The days are compared on their own, so "Tuesday Library" is named "Library".
      def routine_name(item)
        words = Deduper.words(FieldLookup.field(item, :title)).grep_v(REMINDER_WORDS)
        normalize_title_tokens(words.join(" "))
      end

      def extract_item_days(item)
        days = normalize_days(FieldLookup.field(item, :days_of_week))
        return days if days.any?

        date = parse_date(FieldLookup.non_empty_str(item, :start_date))
        date ? [WEEKDAY_CODES[date.wday]] : []
      end

      def days_overlap?(days_a, days_b)
        days_a.any? && days_b.any? && days_a.intersect?(days_b)
      end
    end
  end
end
