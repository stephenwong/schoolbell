# frozen_string_literal: true

require_relative "../errors/quota_errors"
require_relative "../extraction/decisions_client"
require_relative "decision_enricher"
require_relative "deduper"
require_relative "dedup_policy"
require_relative "duplicate_matcher/fallback"
require_relative "notice_deduplicator/batch_builder"
require_relative "notice_deduplicator/resolution"
require_relative "notice_deduplicator/fallback_matching"
require_relative "notice_deduplicator/logging"

module SchoolBell
  module Calendar
    class NoticeDeduplicator
      include BatchBuilder
      include Resolution
      include FallbackMatching
      include Logging

      DETAIL_FIELDS = %i[start_time end_time location action_required deadline].freeze

      CANDIDATE_WINDOW_DAYS = DedupPolicy::CANDIDATE_WINDOW_DAYS
      MAX_CHOICE_OPTIONS = DedupPolicy::MAX_CHOICE_OPTIONS

      def initialize(repo:, decisions_client: nil, enabled: true, logger: nil,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @repo = repo
        @decisions_client = decisions_client
        @enabled = enabled
        @logger = logger
        @clock = clock
        @fallback = DuplicateMatcherFallback.new
        @enricher = DecisionEnricher.new
      end

      def run(deadline: nil)
        counts = { merged: 0, routine_overlaps: 0, flagged: 0 }
        notices = active_notices_by_priority
        routines = @repo.list_routines.reject { |r| r[:status] == "skipped" }
        return counts if notices.size < 2 && routines.empty?

        notices = merge_exact_canonical!(notices, counts, deadline: deadline)
        return finish_expired_sweep(counts) if deadline_exceeded?(deadline)

        notices = merge_deterministic!(notices, counts, deadline: deadline)
        return finish_expired_sweep(counts) if deadline_exceeded?(deadline)

        return counts if notices.size < 2 && routines.empty?

        batch = build_batch(notices, routines)
        return counts if batch[:entries].empty?

        used_decisions = resolve_batch!(batch, counts, deadline: deadline)
        log_deadline_exceeded(counts) if deadline_exceeded?(deadline)
        log_summary(counts, used_decisions: used_decisions)
        counts
      end

      private

      # Partial-counts return path when the sweep deadline expires between
      # phases (#13): log the expiry once and hand back counts so far.
      def finish_expired_sweep(counts)
        log_deadline_exceeded(counts)
        log_summary(counts, used_decisions: false)
        counts
      end

      def deadline_exceeded?(deadline)
        !deadline.nil? && @clock.call >= deadline
      end

      # Shared sweep skeleton for the canonical and deterministic merge
      # phases (#8): owns the state, survivor accumulation, and the
      # deadline tail (an expired deadline appends the unprocessed tail
      # verbatim and stops, #13). The block decides per notice, receiving
      # the survivors so far before the current append, and returns the
      # merge target fingerprint or nil to survive.
      def sweep_merge_candidates(notices, counts, deadline: nil)
        state = { merged_into: {}, skipped: Set.new, counts: counts }

        remaining = []
        notices.each_with_index do |notice, idx|
          if deadline_exceeded?(deadline)
            remaining.concat(notices[idx..])
            break
          end

          target_fp = yield(notice, remaining)
          if target_fp
            merge_duplicate(notice, target_fp, state)
          else
            remaining << notice
          end
        end
        remaining
      end

      def merge_exact_canonical!(notices, counts, deadline: nil)
        canonical_targets = {}
        sweep_merge_candidates(notices, counts, deadline: deadline) do |notice|
          key = Deduper.canonical_key(notice)
          target = canonical_target_for(key, canonical_targets)

          if target && mergeable_source?(notice) && !Deduper.conflicting?(notice, target)
            target[:fingerprint]
          else
            canonical_targets[key] ||= notice unless key[0].empty? || key[1].empty?
            nil
          end
        end
      end

      # The stored canonical target notice for a key (first non-conflicting
      # candidate wins the slot; a conflicting later notice neither merges
      # nor replaces it — #9 deduper site).
      def canonical_target_for(key, canonical_targets)
        return nil if key[0].empty? || key[1].empty?

        canonical_targets[key]
      end

      def merge_deterministic!(notices, counts, deadline: nil)
        sweep_merge_candidates(notices, counts, deadline: deadline) do |notice, remaining|
          match = mergeable_source?(notice) ? @fallback.deterministic_event_match(notice, remaining)&.first : nil
          match ? match[:fingerprint] : nil
        end
      end

      def active_notices_by_priority
        @repo.list_notices
             .reject { |n| n[:status] == "skipped" }
             .sort_by { |n| priority_key(n) }
      end

      def priority_key(notice)
        status_rank = notice[:status] == "approved" ? 0 : 1
        detail_count = DETAIL_FIELDS.count { |field| populated?(notice[field]) }
        [status_rank, -detail_count, created_at_timestamp(notice[:created_at]), notice[:fingerprint].to_s]
      end

      def created_at_timestamp(created)
        if created.is_a?(Time) || created.is_a?(Numeric)
          created.to_f
        elsif created.respond_to?(:to_time)
          created.to_time.to_f
        else
          Float::INFINITY
        end
      end

      def populated?(value)
        value == true || (!value.nil? && value != false && !value.to_s.strip.empty?)
      end
    end
  end
end
