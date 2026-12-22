# frozen_string_literal: true

module SchoolBell
  module Calendar
    class NoticeDeduplicator
      module Logging
        private

        def log_summary(counts, used_decisions:)
          @logger&.info(
            event: "notices_deduplicated", message: "Deduplication sweep completed",
            **counts, used_decisions: used_decisions
          )
        end

        # Per-item sweep failures (#14/#16): logged with the source
        # fingerprint and error class, then the sweep continues.
        def log_item_failure(fingerprint, error)
          @logger&.warn(
            event: "dedup_sweep_item_failed", message: "Dedup sweep item failed",
            fingerprint: fingerprint, error_class: error.class.name, error: error.message
          )
        end

        def log_deadline_exceeded(counts)
          @logger&.warn(
            event: "dedup_sweep_deadline_exceeded",
            message: "Dedup sweep deadline exceeded; returning partial counts",
            **counts
          )
        end

        def log_fallback(error, pending_count)
          @logger&.warn(
            event: "dedup_sweep_fallback",
            message: "Decisions API failed during dedup sweep; falling back to Ruby matcher",
            error_class: error.class.name, error: error.message, pending_events: pending_count
          )
        end
      end
    end
  end
end
