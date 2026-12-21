# frozen_string_literal: true

require "date"
require_relative "../deduper"
require_relative "../field_lookup"

module SchoolBell
  module Calendar
    class DuplicateMatcherFallback
      FILLER_WORDS = %w[annual school day uniform reminder].freeze
      WEEKDAY_CODES = %w[SU MO TU WE TH FR SA].freeze
      HIGH_OVERLAP = 0.8
      MED_OVERLAP = 0.5
      CANDIDATE_WINDOW_DAYS = 30

      def resolve(unmatched_events, unmatched_routines, notices, routines, result)
        unmatched_events.each { |item| match_event(item, notices, routines, result) }
        unmatched_routines.each { |item| match_routine(item, routines, result) }
      end

      def drop_entry(kind, item, reason, score, matched_fingerprint)
        {
          kind: kind,
          title: FieldLookup.field(item, :title),
          reason: reason,
          score: score,
          matched_fingerprint: matched_fingerprint
        }
      end

      def normalize_days(days)
        FieldLookup.clean_list(days).map(&:upcase).uniq
      end

      def normalize_years(years)
        FieldLookup.clean_list(years).map(&:downcase).uniq
      end

      def parse_date(date_str)
        return nil unless date_str

        Date.iso8601(date_str)
      rescue Date::Error
        nil
      end

      def normalize_title_tokens(title)
        title.to_s.downcase.gsub(/[^a-z0-9\s]/, " ").split
             .reject { |word| FILLER_WORDS.include?(word) }
             .map { |word| word.length > 3 && word.end_with?("s") && !word.end_with?("ss") ? word[0...-1] : word }
             .uniq
      end

      def token_similarity(tokens_a, tokens_b)
        return 0.0 if tokens_a.empty? || tokens_b.empty?

        overlap = (tokens_a & tokens_b).size
        (2.0 * overlap) / (tokens_a.size + tokens_b.size)
      end

      def possible_duplicate_entry(item, matched)
        tagged = item.merge(
          "possible_duplicate_of" => matched[:fingerprint],
          "possible_duplicate_title" => matched[:title]
        )
        { event: tagged, fingerprint: Deduper.fingerprint(item), action: :possible_duplicate }
      end

      def within_window?(target_date, candidate_date_str)
        cand_date = target_date && parse_date(candidate_date_str.to_s)
        cand_date ? (target_date - cand_date).abs <= CANDIDATE_WINDOW_DAYS : false
      end

      def decide_event(event, notices, routines)
        outcome, = event_match_outcome(event, notices, routines)
        outcome
      end

      private

      def event_match_outcome(event, notices, routines)
        tokens = normalize_title_tokens(FieldLookup.field(event, :title))
        start_date = FieldLookup.non_empty_str(event, :start_date)
        best_notice, notice_score = best_token_match(tokens, notices.select { |n| n[:start_date] == start_date })

        if best_notice && notice_score >= HIGH_OVERLAP
          return [{ action: :merge, matched_fingerprint: best_notice[:fingerprint], score: notice_score }, best_notice]
        end

        rt_match, rt_score = best_routine_overlap(event, tokens, routines)
        if rt_match && rt_score >= HIGH_OVERLAP
          return [{ action: :routine_overlap, matched_fingerprint: rt_match[:fingerprint], score: rt_score },
                  best_notice]
        end

        if best_notice && notice_score >= MED_OVERLAP
          return [{ action: :possible_duplicate, matched_fingerprint: best_notice[:fingerprint],
                    score: notice_score }, best_notice]
        end

        [{ action: :new, matched_fingerprint: nil, score: 0.0 }, best_notice]
      end

      def match_event(event, notices, routines, result)
        outcome, best_notice = event_match_outcome(event, notices, routines)
        case outcome[:action]
        when :merge
          result[:events] << { event: event, fingerprint: outcome[:matched_fingerprint], action: :merge }
        when :routine_overlap
          result[:dropped] << drop_entry("event", event, "routine_overlap", outcome[:score],
                                         outcome[:matched_fingerprint])
        when :possible_duplicate
          result[:events] << possible_duplicate_entry(event, best_notice)
        else
          result[:events] << { event: event, fingerprint: Deduper.fingerprint(event), action: :new }
        end
      end

      def match_routine(routine, routines, result)
        tokens = normalize_title_tokens(FieldLookup.field(routine, :title))
        matched, score = best_routine_overlap(routine, tokens, routines)
        entry =
          if matched && score >= HIGH_OVERLAP
            { routine: routine, fingerprint: matched[:fingerprint], action: :merge }
          else
            { routine: routine, fingerprint: Deduper.routine_fingerprint(routine), action: :new }
          end
        result[:routines] << entry
      end

      def best_routine_overlap(item, item_tokens, routines)
        item_days = extract_item_days(item)
        item_years = normalize_years(FieldLookup.field(item, :year_groups))
        candidates = routines.select do |rt|
          days_overlap?(item_days, rt[:days_of_week]) && years_overlap?(item_years, rt[:year_groups])
        end
        best_token_match(item_tokens, candidates)
      end

      def best_token_match(tokens, candidates)
        best_cand = nil
        best_score = 0.0
        candidates.each do |cand|
          score = token_similarity(tokens, normalize_title_tokens(cand[:title]))
          if score > best_score
            best_score = score
            best_cand = cand
          end
        end
        [best_cand, best_score]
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

      def years_overlap?(years_a, years_b)
        years_a.empty? || years_b.empty? || years_a.intersect?(years_b)
      end
    end
  end
end
