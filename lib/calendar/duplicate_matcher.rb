# frozen_string_literal: true

require "date"
require "digest"
require_relative "../extraction/decisions_client"
require_relative "../ingestion/quota_breaker"
require_relative "decision_enricher"
require_relative "deduper"
require_relative "duplicate_matcher/fallback"
require_relative "duplicate_matcher/logging"
require_relative "duplicate_matcher/exact_matching"
require_relative "duplicate_matcher/consolidation"
require_relative "duplicate_matcher/decisions_batch"
require_relative "duplicate_matcher/decisions_answers"
require_relative "field_lookup"

module SchoolBell
  module Calendar
    class DuplicateMatcher
      include DuplicateMatcherExactMatching
      include DuplicateMatcherConsolidation
      include DuplicateMatcherDecisionsBatch
      include DuplicateMatcherDecisionsAnswers

      AUTO_MERGE_THRESHOLD = 0.85
      POSSIBLE_DUP_THRESHOLD = 0.45
      DROP_RELEVANCE_THRESHOLD = 0.35
      REVIEW_RELEVANCE_THRESHOLD = 0.70
      CANDIDATE_WINDOW_DAYS = 30
      MAX_CHOICE_OPTIONS = 250
      MAX_MENTIONS = 5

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
        data = routine || {}
        title = FieldLookup.field(data, :title).to_s.strip.downcase
        year_groups = Array(FieldLookup.field(data, :year_groups))
                      .map { |yr| yr.to_s.strip }.reject(&:empty?).sort.join(",")
        days_of_week = Array(FieldLookup.field(data, :days_of_week))
                       .map { |day| day.to_s.strip.upcase }.reject(&:empty?).sort.join(",")
        Digest::SHA256.hexdigest("routine:#{title}:#{year_groups}:#{days_of_week}")
      end

      def match_all(events:, routines:, existing_notices:, existing_routines:, deadline: nil)
        notice_index = index_items(existing_notices, :event)
        routine_index = index_items(existing_routines, :routine)
        result = { events: [], routines: [], dropped: [] }

        consolidated_events = consolidate_events(events)
        unmatched_events = partition_exact(consolidated_events, notice_index, :event, result[:events])
        unmatched_routines = partition_exact(routines, routine_index, :routine, result[:routines])
        return result if unmatched_events.empty? && unmatched_routines.empty?

        candidate_notices = active_candidate_index(notice_index)
        candidate_routines = active_routine_index(routine_index)
        if @enabled && @decisions_client
          resolve_with_decisions(unmatched_events, unmatched_routines, candidate_notices, candidate_routines, result,
                                 deadline: deadline)
        else
          @fallback.resolve(unmatched_events, unmatched_routines, candidate_notices.values,
                            candidate_routines.values, result)
        end
        result
      end

      private

      # rubocop:disable-next Metrics/ParameterLists
      def resolve_with_decisions(unmatched_events, unmatched_routines, notice_index, routine_index, result,
                                 deadline: nil)
        if deadline && (@clock.call >= deadline)
          raise Extraction::DecisionError, "Decisions API skipped due to deadline"
        end

        batch = build_batch(unmatched_events, unmatched_routines, notice_index, routine_index)
        answers = if deadline
                    @decisions_client.decide(input: batch[:input], questions: batch[:questions], deadline: deadline)
                  else
                    @decisions_client.decide(input: batch[:input], questions: batch[:questions])
                  end
        apply_answers(batch[:event_entries], :event, answers, result)
        apply_answers(batch[:routine_entries], :routine, answers, result)
        @matcher_logger.log_match(unmatched_events, unmatched_routines, batch, result)
      rescue Extraction::DecisionError, Ingestion::QuotaError => e
        @matcher_logger.log_fallback(e, unmatched_events, unmatched_routines)
        @fallback.resolve(unmatched_events, unmatched_routines, notice_index.values, routine_index.values, result)
      end
    end
  end
end
