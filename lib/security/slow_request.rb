# frozen_string_literal: true

require_relative "safe_log"

module SchoolBell
  module Security
    # Times the full downstream stack and logs only requests at or over
    # the threshold (BL-021 Step 0). Observational only: responses and
    # exceptions pass through unchanged, and logging failures never
    # alter the response (SafeLog is fail-silent). The `first_request`
    # flag marks the first completed request in this process — the
    # cold-start hit — and flips on every completed request.
    class SlowRequest
      DEFAULT_THRESHOLD_MS = 1000
      PATH_MAX_LENGTH = 256

      def initialize(app, logger: nil, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                     threshold_ms: DEFAULT_THRESHOLD_MS)
        @app = app
        @logger = logger
        @clock = clock
        @threshold_ms = threshold_ms
        @mutex = Mutex.new
        @seen_first = false
      end

      def call(env)
        started_at = @clock.call
        response = @app.call(env)
        log_if_slow(env, response, started_at)
        response
      end

      private

      def log_if_slow(env, response, started_at)
        first_request = claim_first_request
        elapsed_ms = (@clock.call - started_at) * 1000
        return if elapsed_ms < @threshold_ms

        SafeLog.info(@logger, event: "slow_request", message: "Slow request",
                              method: env["REQUEST_METHOD"].to_s,
                              path: env["PATH_INFO"].to_s[0, PATH_MAX_LENGTH],
                              status: response[0], duration_ms: elapsed_ms.round,
                              first_request: first_request)
      rescue StandardError
        nil
      end

      def claim_first_request
        @mutex.synchronize do
          first = !@seen_first
          @seen_first = true
          first
        end
      end
    end
  end
end
