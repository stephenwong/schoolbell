# frozen_string_literal: true

require_relative "../field_lookup"

module SchoolBell
  module Dedup
    # Single home for the dedup engines' shared thresholds, windows, and
    # shortlist ranking (#243 steps 2–3). DuplicateMatcher and
    # NoticeDeduplicator keep backward-compatible constant aliases pointing
    # here; both orchestrators and their summarize_* families stay separate.
    # No persisted shape changes: engines supply their own candidates and
    # only the ranking/approved tie-break policy is shared.
    module DedupPolicy
      module_function

      AUTO_MERGE_THRESHOLD = 0.75
      POSSIBLE_DUP_THRESHOLD = 0.45
      # Matcher-only relevance bands: the deduper sweep has no drop/review
      # relevance band, so NoticeDeduplicator deliberately has no aliases
      # for these two (pinned in dedup_contract_parity_spec).
      DROP_RELEVANCE_THRESHOLD = 0.35
      REVIEW_RELEVANCE_THRESHOLD = 0.70
      # Origin: DuplicateMatcherFallback::CANDIDATE_WINDOW_DAYS. The literal
      # now lives here; Fallback keeps a backward-compatible alias.
      CANDIDATE_WINDOW_DAYS = 30
      MAX_CHOICE_OPTIONS = 250
      # Choice criteria always append the new-item option on top of the
      # shortlist, so the shortlist itself reserves one slot to stay within
      # MAX_CHOICE_OPTIONS (the "- 1" reserve-slot rule, #51).
      SHORTLIST_LIMIT = MAX_CHOICE_OPTIONS - 1
      HIGH_OVERLAP = 0.8
      MED_OVERLAP = 0.5
      NEW_ITEM_CHOICE_ID = "new_item"
      # Added to each "which one does this duplicate?" question.
      ROUTINE_NEWS_HINT = "An event that cancels, moves or changes a weekly routine is new, not a duplicate of it."

      # Items in the calendar rank before all others: an event is "approved"
      # there, and a routine is "synced". Status is read through FieldLookup so
      # string- and symbol-keyed records behave identically (#3).
      def approved_rank(record)
        %w[approved synced].include?(FieldLookup.non_empty_str(record, :status)) ? 0 : 1
      end

      def approved_first_ordered(candidates)
        candidates.each_with_index
                  .sort_by { |cand, idx| [approved_rank(cand), idx] }
                  .map(&:first)
      end

      def answer_key(id, suffix)
        "#{id}_#{suffix}"
      end

      # Shared shortlist ranking (#243 step 3): similarity desc, approved
      # tie-break, date proximity, then the engine-supplied enumerate
      # position. Each projected candidate is a Hash with :entry (the
      # engine's original candidate entry), :title, :status, and
      # :start_date. `target_date` is engine-supplied (nil for routines,
      # whose candidates then all sit at infinite date distance). The
      # fallback collaborator supplies token similarity and date distance;
      # it is injected so this module needs no load-time dependency on it.
      def rank_shortlist(projected_candidates, target_tokens:, target_date:, fallback:)
        projected_candidates.each_with_index
                            .sort_by do |entry, idx|
                              similarity = fallback.token_similarity(
                                target_tokens, fallback.normalize_title_tokens(entry[:title])
                              )
                              [-similarity, approved_rank(entry),
                               fallback.absolute_day_distance(target_date, entry[:start_date]), idx]
                            end
                            .map(&:first)
      end
    end
  end
end
