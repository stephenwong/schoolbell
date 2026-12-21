# frozen_string_literal: true

require_relative "../errors/quota_errors"
require_relative "../extraction/decisions_client"
require_relative "decision_enricher"
require_relative "deduper"
require_relative "duplicate_matcher"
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

      def initialize(repo:, decisions_client: nil, enabled: true, logger: nil)
        @repo = repo
        @decisions_client = decisions_client
        @enabled = enabled
        @logger = logger
        @fallback = DuplicateMatcherFallback.new
        @enricher = DecisionEnricher.new
      end

      def run
        counts = { merged: 0, routine_overlaps: 0, flagged: 0 }
        notices = active_notices_by_priority
        routines = @repo.list_routines.reject { |r| r[:status] == "skipped" }
        return counts if notices.size < 2 && routines.empty?

        notices = merge_exact_canonical!(notices, counts)
        notices = merge_deterministic!(notices, counts)
        return counts if notices.size < 2 && routines.empty?

        batch = build_batch(notices, routines)
        return counts if batch[:entries].empty?

        used_decisions = resolve_batch!(batch, counts)
        log_summary(counts, used_decisions: used_decisions)
        counts
      end

      private

      def merge_exact_canonical!(notices, counts)
        canonical_targets = {}
        state = { merged_into: {}, skipped: Set.new, counts: counts }

        notices.each_with_object([]) do |notice, remaining|
          key = Deduper.canonical_key(notice)
          target_fp = key[0].empty? || key[1].empty? ? nil : canonical_targets[key]

          if target_fp && mergeable_source?(notice)
            merge_duplicate(notice, target_fp, state)
          else
            canonical_targets[key] ||= notice[:fingerprint] unless key[0].empty? || key[1].empty?
            remaining << notice
          end
        end
      end

      def merge_deterministic!(notices, counts)
        state = { merged_into: {}, skipped: Set.new, counts: counts }

        notices.each_with_object([]) do |notice, remaining|
          match = mergeable_source?(notice) ? @fallback.deterministic_event_match(notice, remaining)&.first : nil
          if match
            merge_duplicate(notice, match[:fingerprint], state)
          else
            remaining << notice
          end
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
