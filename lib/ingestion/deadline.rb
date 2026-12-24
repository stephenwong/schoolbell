# frozen_string_literal: true

module SchoolBell
  module Ingestion
    # Internal monotonic deadline value type shared by Pipeline/UrlFetcher
    # arithmetic. External boundaries still pass Float seconds (or nil);
    # conversion happens at entry points and values are unwrapped with
    # `to_f` before crossing to the AI client/Matcher/fetch_image.
    class Deadline
      DEFAULT_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

      def self.after(seconds, clock: DEFAULT_CLOCK)
        new(clock.call + seconds, clock: clock)
      end

      def self.coerce(value, clock: DEFAULT_CLOCK)
        return nil if value.nil?
        return value if value.is_a?(Deadline)

        new(value.to_f, clock: clock)
      end

      def initialize(value, clock: DEFAULT_CLOCK)
        @value = value.to_f
        @clock = clock
      end

      def bounded_by(seconds)
        candidate = self.class.after(seconds, clock: @clock)
        @value <= candidate.to_f ? self : candidate
      end

      def expired?
        @clock.call >= @value
      end

      def remaining
        @value - @clock.call
      end

      def to_f
        @value
      end
    end
  end
end
