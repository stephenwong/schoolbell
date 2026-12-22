# frozen_string_literal: true

require_relative "plain_text_response"
require_relative "safe_log"

module SchoolBell
  module Security
    # Narrow guard immediately outside Rack::Attack (#43). The limiter store
    # still raises on failure (fail-visible per ADR-017); this guard only
    # translates that raise into a logged, controlled 503 so Headers can
    # decorate it instead of Puma's bare header-less 500 leaking out.
    class RateLimitGuard
      def initialize(app, logger: nil)
        @app = app
        @logger = logger
      end

      def call(env)
        @app.call(env)
      rescue StandardError => e
        SafeLog.error_event(
          @logger, e, event: "rate_limit_store_unavailable", message: "Rate limiter store raised"
        )
        PlainTextResponse.build(503, "Service Unavailable")
      end
    end
  end
end
