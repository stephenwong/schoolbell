# frozen_string_literal: true

require "date"
require_relative "../deduper"
require_relative "../dedup_policy"
require_relative "../../field_lookup"
require_relative "../../year_groups"
require_relative "different_events"
require_relative "routine_overlap"

module SchoolBell
  module Dedup
    class DuplicateMatcherFallback
      include DifferentEvents
      include RoutineOverlap

      FILLER_WORDS = %w[annual school day uniform reminder].freeze
      HIGH_OVERLAP = DedupPolicy::HIGH_OVERLAP
      MED_OVERLAP = DedupPolicy::MED_OVERLAP
      CANDIDATE_WINDOW_DAYS = DedupPolicy::CANDIDATE_WINDOW_DAYS
      MIN_QUOTE_TOKENS = 6
      MIN_TOKEN_COUNT = 2

      def resolve(unmatched_events, unmatched_routines, notices, routines, result)
        unmatched_events.each { |item| match_event(item, notices, routines, result) }
        unmatched_routines.each { |item| match_routine(item, routines, result) }
      end

      # Shared result-entry shape for matcher/deduper consumers (#50);
      # possible_duplicate_entry keeps its special tagged shape.
      def result_entry(kind, item, fingerprint, action)
        { kind => item, fingerprint: fingerprint, action: action }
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
        FieldLookup.clean_list(years).flat_map { |label| YearGroups.years_in(label) }.map(&:downcase).uniq
      end

      def parse_date(date_str)
        return nil unless date_str

        Date.iso8601(date_str)
      rescue Date::Error
        nil
      end

      def normalize_title_tokens(title)
        Deduper.words(title)
               .map { |word| word.sub(/\Ayrs?\z/, "year") }
               .map { |word| word.length > 3 && word.end_with?("s") && !word.end_with?("ss") ? word[0...-1] : word }
               .reject { |word| FILLER_WORDS.include?(word) || Deduper::STOP_WORDS.include?(word) }
               .uniq
      end

      def normalized_quotes(item)
        quotes = [FieldLookup.field(item, :source_quote)]
        Array(FieldLookup.field(item, :mentions)).each do |mention|
          quotes << FieldLookup.field(mention, :quote) if mention.is_a?(Hash)
        end
        quotes.map { |quote| Deduper.normalize_title(quote) }.reject(&:empty?).uniq
      end

      # Two mentions that quote the same sentence are one event under two names,
      # unless the sentence names them both.
      # Public so consolidation can delegate instead of re-implementing
      # the shared-quote test (#52).
      def shared_long_quote?(item_a, item_b, shared: normalized_quotes(item_a) & normalized_quotes(item_b))
        quotes = shared.select { |quote| quote.split.size >= MIN_QUOTE_TOKENS }
        return false if quotes.empty?

        titles = [item_a, item_b].map { |item| normalize_title_tokens(FieldLookup.field(item, :title)) }
        !each_has_own_word?(*titles) || quotes.any? { |quote| !names_both?(normalize_title_tokens(quote), *titles) }
      end

      # The model often adds a word to a name, as in "Last Day of Term 4". So one word may
      # be missing from the sentence, if it has most of two names that share no words.
      def names_both?(sentence, *titles)
        missing = titles.flatten - sentence
        missing.empty? || (missing.one? && !titles.first.intersect?(titles.last) &&
          titles.all? { |title| (title & sentence).size * 2 > title.size })
      end

      # One title may say more than the other. "Boys Gala Day" and "Girls Gala
      # Day" are nearly the same words, but name different events.
      def same_title?(tokens_a, tokens_b)
        token_similarity(tokens_a, tokens_b) >= HIGH_OVERLAP && !each_has_own_word?(tokens_a, tokens_b)
      end

      def deterministic_event_match(item, candidates)
        date = FieldLookup.non_empty_str(item, :start_date)
        return nil unless date

        eligible = ordered_candidates(candidates.select { |cand| deterministic_guards?(item, cand, date) })
        quote_match = unique_quote_match(item, eligible)
        return [quote_match, 1.0] if quote_match

        best_token_deterministic_match(item, eligible)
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
        absolute_day_distance(target_date, candidate_date_str) <= CANDIDATE_WINDOW_DAYS
      end

      # Absolute distance in days between the target date and a candidate
      # date string; Float::INFINITY when either side is missing/unparsable
      # (shared by within_window? above and DedupPolicy ranking, #51).
      def absolute_day_distance(target_date, candidate_date_str)
        cand_date = target_date && parse_date(candidate_date_str.to_s)
        cand_date ? (target_date - cand_date).abs : Float::INFINITY
      end

      # Public outcome is exactly action/matched_fingerprint/score; the
      # internal :candidate_notice slot (used only for possible_duplicate)
      # is stripped here (#56).
      def decide_event(event, notices, routines)
        event_match_outcome(event, notices, routines).slice(:action, :matched_fingerprint, :score)
      end

      private

      def event_match_outcome(event, notices, routines)
        det_match, det_score = deterministic_event_match(event, notices)
        if det_match
          matched_fp = FieldLookup.field(det_match, :fingerprint)
          return { action: :merge, matched_fingerprint: matched_fp, score: det_score,
                   candidate_notice: det_match }
        end

        tokens = normalize_title_tokens(FieldLookup.field(event, :title))
        start_date = FieldLookup.non_empty_str(event, :start_date)
        best_notice, notice_score = best_token_candidate(tokens, notices.select { |n| n[:start_date] == start_date })

        rt_match, rt_score = routine_reminded_by(event, routines)
        if rt_match
          return { action: :routine_overlap, matched_fingerprint: rt_match[:fingerprint], score: rt_score,
                   candidate_notice: best_notice }
        end

        if best_notice && notice_score >= MED_OVERLAP
          return { action: :possible_duplicate, matched_fingerprint: best_notice[:fingerprint],
                   score: notice_score, candidate_notice: best_notice }
        end

        { action: :new, matched_fingerprint: nil, score: 0.0, candidate_notice: best_notice }
      end

      def match_event(event, notices, routines, result)
        outcome = event_match_outcome(event, notices, routines)
        case outcome[:action]
        when :merge
          result[:events] << result_entry(:event, event, outcome[:matched_fingerprint], :merge)
        when :routine_overlap
          result[:dropped] << drop_entry("event", event, "routine_overlap", outcome[:score],
                                         outcome[:matched_fingerprint])
        when :possible_duplicate
          result[:events] << possible_duplicate_entry(event, outcome[:candidate_notice])
        else
          result[:events] << result_entry(:event, event, Deduper.fingerprint(event), :new)
        end
      end

      def match_routine(routine, routines, result)
        matched, = best_routine_overlap(routine, routines)
        entry =
          if matched
            result_entry(:routine, routine, matched[:fingerprint], :merge)
          else
            result_entry(:routine, routine, Deduper.routine_fingerprint(routine), :new)
          end
        result[:routines] << entry
      end

      def ordered_candidates(candidates)
        DedupPolicy.approved_first_ordered(candidates)
      end

      def deterministic_guards?(item, cand, date)
        return false unless FieldLookup.non_empty_str(cand, :start_date) == date

        !Deduper.conflicting?(item, cand) && !different_event?(item, cand)
      end

      def unique_quote_match(item, eligible)
        quotes = normalized_quotes(item)
        return nil if quotes.empty?

        matches = eligible.select { |cand| shared_long_quote?(item, cand, shared: quotes & saved_quotes(cand)) }
        matches.size == 1 ? matches.first : nil
      end

      # A saved event is compared with every new one, so its words are only
      # worked out once and kept on it for the rest of the scan.
      def saved_quotes(saved)
        saved[:quotes] ||= normalized_quotes(saved)
      end

      def saved_title_tokens(saved)
        saved[:title_tokens] ||= normalize_title_tokens(FieldLookup.field(saved, :title))
      end

      # The closest title and its score, or [nil, 0.0] (#48).
      def best_token_candidate(tokens, candidates, min_tokens: 0)
        best_cand = nil
        best_score = 0.0
        candidates.each do |cand|
          cand_tokens = saved_title_tokens(cand)
          next if cand_tokens.size < min_tokens

          score = token_similarity(tokens, cand_tokens)
          if score > best_score
            best_score = score
            best_cand = cand
          end
        end
        [best_cand, best_score]
      end

      def best_token_deterministic_match(item, eligible)
        tokens = normalize_title_tokens(FieldLookup.field(item, :title))
        return nil if tokens.size < MIN_TOKEN_COUNT

        same_titled = eligible.select { |cand| same_title?(tokens, saved_title_tokens(cand)) }
        best_cand, best_score = best_token_candidate(tokens, same_titled, min_tokens: MIN_TOKEN_COUNT)
        best_cand ? [best_cand, best_score] : nil
      end
    end
  end
end
