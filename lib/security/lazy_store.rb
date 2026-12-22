# frozen_string_literal: true

require "monitor"

module SchoolBell
  module Security
    # Rack::Attack cache store that delegates to a lazily resolved store
    # (BL-021 Phase 1). Resolution happens on first use under a monitor, so
    # concurrent first hits resolve exactly once; a resolution failure
    # propagates (fail-visible through RateLimitGuard) and is not memoized,
    # so the next request retries resolution instead of serving counters
    # from a fallback store. ADR-017 store semantics are unchanged.
    class LazyStore
      def initialize(resolver)
        @resolver = resolver
        @resolved_store = nil
        @monitor = Monitor.new
      end

      def read(key)
        resolved_store.read(key)
      end

      def write(key, value, expires_in: nil)
        resolved_store.write(key, value, expires_in: expires_in)
      end

      def increment(key, amount = 1, expires_in: nil)
        resolved_store.increment(key, amount, expires_in: expires_in)
      end

      def delete(key)
        resolved_store.delete(key)
      end

      def clear
        resolved_store.clear
      end

      private

      def resolved_store
        @monitor.synchronize { @resolved_store ||= @resolver.call }
      end
    end
  end
end
