# frozen_string_literal: true

require "faraday"
require "json"
require "timeout"

module SchoolBell
  module Extraction
    class GeminiHttpTransport
      BASE_URL = "https://generativelanguage.googleapis.com"
      OPEN_TIMEOUT = 10

      class TimeoutFailure < StandardError; end

      class TransportFailure < StandardError
        attr_reader :original_class

        def initialize(original_class)
          @original_class = original_class
          super("transport error")
        end

        def message_for(prefix)
          "#{prefix} API transport error: #{original_class}"
        end
      end

      def initialize(api_key:, read_timeout:, connection: nil,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @api_key = api_key
        @read_timeout = read_timeout
        @connection = connection || build_connection
        @clock = clock
      end

      def remaining_budget(deadline)
        return nil unless deadline

        deadline - @clock.call
      end

      def post_gemini_json(path:, payload:, remaining_budget: nil)
        raise TimeoutFailure, "request timed out" if remaining_budget && remaining_budget <= 0

        # Per-phase timeouts alone do not bound the whole POST (each phase can
        # consume the full remaining budget in Net::HTTP); wrap the POST in a
        # total timeout so remaining_budget is a wall-clock bound (#50).
        request = proc do
          @connection.post(path) do |req|
            if remaining_budget
              req.options.open_timeout = capped_timeout(OPEN_TIMEOUT, remaining_budget)
              req.options.timeout = capped_timeout(@read_timeout, remaining_budget)
            end
            req.headers["Content-Type"] = "application/json"
            req.headers["x-goog-api-key"] = @api_key
            req.body = JSON.generate(payload)
          end
        end
        remaining_budget ? Timeout.timeout(remaining_budget, &request) : request.call
      rescue Faraday::TimeoutError, Net::OpenTimeout, Net::ReadTimeout, Timeout::Error
        raise TimeoutFailure, "request timed out"
      rescue Faraday::Error => e
        raise TimeoutFailure, "request timed out" if e.cause.is_a?(Timeout::Error)

        raise TransportFailure, e.class
      end

      private

      def capped_timeout(limit, budget)
        budget ? [limit, budget].min : limit
      end

      def build_connection
        Faraday.new(url: BASE_URL) do |f|
          f.options.open_timeout = capped_timeout(OPEN_TIMEOUT, nil)
          f.options.timeout = capped_timeout(@read_timeout, nil)
        end
      end
    end
  end
end
