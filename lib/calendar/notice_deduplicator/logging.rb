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
