# frozen_string_literal: true

require "date"
require "digest"
require_relative "../errors/quota_errors"
require_relative "../extraction/decisions_client"
require_relative "../validation_constants"
require_relative "decision_enricher"
require_relative "deduper"
require_relative "dedup_policy"
require_relative "duplicate_matcher/fallback"
require_relative "duplicate_matcher/logging"
require_relative "duplicate_matcher/exact_matching"
require_relative "duplicate_matcher/consolidation"
require_relative "duplicate_matcher/decisions_batch"
require_relative "duplicate_matcher/decisions_answers"
require_relative "duplicate_matcher/routine_mentions"
require_relative "../field_lookup"

module SchoolBell
  module Dedup
    class DuplicateMatcher
      include DuplicateMatcherExactMatching
      include DuplicateMatcherConsolidation
      include DuplicateMatcherDecisionsBatch
      include DuplicateMatcherDecisionsAnswers
      include DuplicateMatcherRoutineMentions

      AUTO_MERGE_THRESHOLD = DedupPolicy::AUTO_MERGE_THRESHOLD
      POSSIBLE_DUP_THRESHOLD = DedupPolicy::POSSIBLE_DUP_THRESHOLD
      DROP_RELEVANCE_THRESHOLD = DedupPolicy::DROP_RELEVANCE_THRESHOLD
      REVIEW_RELEVANCE_THRESHOLD = DedupPolicy::REVIEW_RELEVANCE_THRESHOLD
      CANDIDATE_WINDOW_DAYS = DedupPolicy::CANDIDATE_WINDOW_DAYS
      MAX_CHOICE_OPTIONS = DedupPolicy::MAX_CHOICE_OPTIONS
      MAX_MENTIONS = ValidationConstants::MAX_MENTIONS

      def initialize(decisions_client: nil, enabled: true, logger: nil,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @decisions_client = decisions_client
        @enabled = enabled
        @logger = logger
        @clock = clock
        @matcher_logger = DuplicateMatcherLogger.new(logger)
        @fallback = DuplicateMatcherFallback.new
        @enricher = DecisionEnricher.new
      end

      def self.routine_fingerprint(routine)
        Deduper.routine_fingerprint(routine)
      end

      def match_all(events:, routines:, existing_notices:, existing_routines:, deadline: nil)
        notice_index = index_items(existing_notices, :event)
        routine_index = index_items(existing_routines, :routine)
        result = { events: [], routines: [], dropped: [] }

        consolidated_events = consolidate_events(events)
        unmatched_events = partition_exact(consolidated_events, notice_index, :event, result[:events])
        routines = consolidate_routines(routines, routine_index)
        unmatched_routines = partition_exact(routines, routine_index, :routine, result[:routines])
        unmatched_events = partition_deterministic_events(unmatched_events, notice_index, result[:events])
        if unmatched_events.any? || unmatched_routines.any?
          resolve_unmatched(unmatched_events, unmatched_routines, notice_index, routine_index, result,
                            deadline: deadline)
        end
        result[:routines] = settle_routines(result[:routines], routine_index)
        result
      end

      private

      # rubocop:disable-next Metrics/ParameterLists
      def resolve_unmatched(unmatched_events, unmatched_routines, notice_index, routine_index, result, deadline: nil)
        candidate_notices = active_candidate_index(notice_index)
        candidate_routines = active_routine_index(routine_index)
        if @enabled && @decisions_client
          resolve_with_decisions(unmatched_events, unmatched_routines, candidate_notices, candidate_routines, result,
                                 deadline: deadline)
        else
          @fallback.resolve(unmatched_events, unmatched_routines, candidate_notices.values,
                            candidate_routines.values, result)
        end
      end

      # rubocop:disable-next Metrics/ParameterLists
      def resolve_with_decisions(unmatched_events, unmatched_routines, notice_index, routine_index, result,
                                 deadline: nil)
        if deadline && (@clock.call >= deadline)
          raise Extraction::DecisionError, "Decisions API skipped due to deadline"
        end

        batch = build_batch(unmatched_events, unmatched_routines, notice_index, routine_index)
        answers = @decisions_client.decide(input: batch[:input], questions: batch[:questions], deadline: deadline)
        validate_core_answers!(batch[:event_entries] + batch[:routine_entries], answers)
        apply_answers(batch[:event_entries], :event, answers, result)
        apply_answers(batch[:routine_entries], :routine, answers, result)
        @matcher_logger.log_match(unmatched_events, unmatched_routines, batch, result)
      rescue Extraction::DecisionError, QuotaErrors::QuotaError => e
        @matcher_logger.log_fallback(e, unmatched_events, unmatched_routines)
        @fallback.resolve(unmatched_events, unmatched_routines, notice_index.values, routine_index.values, result)
      end
    end
  end
end
