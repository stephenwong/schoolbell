# frozen_string_literal: true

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
        safe_log(e)
        [503, { "content-type" => "text/plain" }, ["Service Unavailable"]]
      end

      private

      def safe_log(error)
        @logger&.error(
          event: "rate_limit_store_unavailable",
          message: "Rate limiter store raised",
          error_class: error.class.name
        )
      rescue StandardError
        nil
      end
    end
  end
end
