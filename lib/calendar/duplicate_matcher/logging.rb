# frozen_string_literal: true

module SchoolBell
  module Calendar
    class DuplicateMatcherLogger
      def initialize(logger)
        @logger = logger
      end

      def log_match(unmatched_events, unmatched_routines, batch, result)
        @logger&.info(
          event: "decisions_match",
          message: "Decisions API matched items",
          **unmatched_counts(unmatched_events, unmatched_routines),
          questions: batch[:questions].size,
          dropped: result[:dropped].size
        )
      end

      def log_fallback(error, unmatched_events, unmatched_routines)
        @logger&.warn(
          event: "decisions_fallback",
          message: "Decisions API failed; falling back to Ruby matcher",
          error_class: error.class.name,
          error: error.message,
          **unmatched_counts(unmatched_events, unmatched_routines)
        )
      end

      private

      def unmatched_counts(unmatched_events, unmatched_routines)
        { unmatched_events: unmatched_events.size, unmatched_routines: unmatched_routines.size }
      end
    end
  end
end
