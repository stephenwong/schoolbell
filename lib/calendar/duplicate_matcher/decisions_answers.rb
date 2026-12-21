# frozen_string_literal: true

module SchoolBell
  module Calendar
    class DuplicateMatcher
      module DuplicateMatcherDecisionsAnswers
        private

        def apply_answers(entries, kind, answers, result)
          entries.each do |entry|
            item = entry[:item]
            rel_score = @enricher.extract_noul_score(answers["#{entry[:id]}_rel"])
            if drop_for_relevance?(rel_score)
              next result[:dropped] << @fallback.drop_entry(kind.to_s, item, "low_relevance", rel_score, nil)
            end

            item = item.merge("needs_review" => true) if review_for_relevance?(rel_score)
            item = @enricher.apply_event(item, entry[:id], answers) if kind == :event
            apply_item_choice(item, kind, entry, answers, result)
          end
        end

        def apply_item_choice(item, kind, entry, answers, result)
          picked_id, prob = @enricher.extract_duplicate_choice(answers["#{entry[:id]}_dup"])
          matched = find_shortlist_candidate(entry[:shortlist], picked_id)
          if matched && prob >= DuplicateMatcher::AUTO_MERGE_THRESHOLD
            return record_matched_choice(item, kind, matched, prob, result)
          end

          if kind == :event && matched && matched[:kind] == :event &&
             prob >= DuplicateMatcher::POSSIBLE_DUP_THRESHOLD
            return result[:events] << @fallback.possible_duplicate_entry(item, matched)
          end

          item = @enricher.apply_routine_check(item, answers["#{entry[:id]}_rtn"]) if kind == :event
          bucket = kind == :event ? :events : :routines
          result[bucket] << { kind => item, fingerprint: compute_fingerprint(item, kind), action: :new }
        end

        def record_matched_choice(item, kind, matched, prob, result)
          if kind == :event && matched[:kind] == :routine
            return result[:dropped] << @fallback.drop_entry("event", item, "routine_overlap", prob,
                                                            matched[:fingerprint])
          end

          bucket = kind == :event ? :events : :routines
          result[bucket] << { kind => item, fingerprint: matched[:fingerprint], action: :merge }
        end

        def drop_for_relevance?(score)
          !score.nil? && score < DuplicateMatcher::DROP_RELEVANCE_THRESHOLD
        end

        def review_for_relevance?(score)
          !score.nil? && score >= DuplicateMatcher::DROP_RELEVANCE_THRESHOLD &&
            score < DuplicateMatcher::REVIEW_RELEVANCE_THRESHOLD
        end

        def find_shortlist_candidate(shortlist, picked_id)
          return nil if picked_id.nil? || picked_id == "new_item"

          shortlist.find { |entry| entry[:id] == picked_id }&.fetch(:cand)
        end
      end
    end
  end
end
