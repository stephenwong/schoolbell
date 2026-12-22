# frozen_string_literal: true

require_relative "../dedup_policy"

module SchoolBell
  module Calendar
    class DuplicateMatcher
      module DuplicateMatcherDecisionsAnswers
        private

        def apply_answers(entries, kind, answers, result)
          entries.each do |entry|
            item = entry[:item]
            rel_score = @enricher.extract_noul_score(answers[DedupPolicy.answer_key(entry[:id], "rel")])
            if drop_for_relevance?(rel_score)
              next result[:dropped] << @fallback.drop_entry(kind.to_s, item, "low_relevance", rel_score, nil)
            end

            item = item.merge("needs_review" => true) if review_for_relevance?(rel_score)
            item = @enricher.apply_event(item, entry[:id], answers) if kind == :event
            apply_item_choice(item, kind, entry, answers, result)
          end
        end

        def validate_core_answers!(entries, answers)
          raise Extraction::DecisionError, "Decisions API answers missing" unless answers.is_a?(Hash)

          entries.each do |entry|
            rel_key = DedupPolicy.answer_key(entry[:id], "rel")
            rel_score = @enricher.extract_noul_score(answers[rel_key])
            raise Extraction::DecisionError, "Decisions API missing usable #{rel_key}" if rel_score.nil?

            next unless entry[:shortlist]&.any?

            allowed_ids = entry[:shortlist].map { |cand| cand[:id] }
            dup_key = DedupPolicy.answer_key(entry[:id], "dup")
            dup_answer = answers[dup_key]
            unless @enricher.usable_duplicate_answer?(dup_answer, allowed_ids)
              raise Extraction::DecisionError, "Decisions API missing usable #{dup_key}"
            end
          end
        end

        def apply_item_choice(item, kind, entry, answers, result)
          dup_answer = answers[DedupPolicy.answer_key(entry[:id], "dup")]
          picked_id, prob = @enricher.extract_duplicate_choice(dup_answer)
          matched = find_shortlist_candidate(entry[:shortlist], picked_id)
          if matched && prob >= DuplicateMatcher::AUTO_MERGE_THRESHOLD
            return record_matched_choice(item, kind, matched, prob, result)
          end

          aggregate = @enricher.extract_duplicate_aggregate_probability(dup_answer)
          if kind == :event && matched && matched[:kind] == :event &&
             (prob >= DuplicateMatcher::POSSIBLE_DUP_THRESHOLD ||
              (!aggregate.nil? && aggregate >= DuplicateMatcher::AUTO_MERGE_THRESHOLD))
            return result[:events] << @fallback.possible_duplicate_entry(item, matched)
          end

          if kind == :event
            rtn_key = DedupPolicy.answer_key(entry[:id], "rtn")
            item = @enricher.apply_routine_check(item, answers[rtn_key])
          end
          result[bucket_for(kind)] << @fallback.result_entry(kind, item, compute_fingerprint(item, kind), :new)
        end

        def record_matched_choice(item, kind, matched, prob, result)
          if kind == :event && matched[:kind] == :routine
            return result[:dropped] << @fallback.drop_entry("event", item, "routine_overlap", prob,
                                                            matched[:fingerprint])
          end

          result[bucket_for(kind)] << @fallback.result_entry(kind, item, matched[:fingerprint], :merge)
        end

        def bucket_for(kind)
          kind == :event ? :events : :routines
        end

        def drop_for_relevance?(score)
          !score.nil? && score < DuplicateMatcher::DROP_RELEVANCE_THRESHOLD
        end

        def review_for_relevance?(score)
          !score.nil? && score >= DuplicateMatcher::DROP_RELEVANCE_THRESHOLD &&
            score < DuplicateMatcher::REVIEW_RELEVANCE_THRESHOLD
        end

        def find_shortlist_candidate(shortlist, picked_id)
          return nil if picked_id.nil? || picked_id == DedupPolicy::NEW_ITEM_CHOICE_ID

          shortlist.find { |entry| entry[:id] == picked_id }&.fetch(:cand)
        end
      end
    end
  end
end
