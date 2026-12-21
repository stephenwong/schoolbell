# frozen_string_literal: true

require "faraday"
require "json"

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
        @connection.post(path) do |req|
          if remaining_budget
            req.options.open_timeout = [OPEN_TIMEOUT, remaining_budget].min
            req.options.timeout = [@read_timeout, remaining_budget].min
          end
          req.headers["Content-Type"] = "application/json"
          req.headers["x-goog-api-key"] = @api_key
          req.body = JSON.generate(payload)
        end
      rescue Faraday::TimeoutError, Net::OpenTimeout, Net::ReadTimeout, Timeout::Error
        raise TimeoutFailure, "request timed out"
      rescue Faraday::Error => e
        raise TimeoutFailure, "request timed out" if e.cause.is_a?(Timeout::Error)

        raise TransportFailure, e.class
      end

      private

      def build_connection
        Faraday.new(url: BASE_URL) do |f|
          f.options.open_timeout = OPEN_TIMEOUT
          f.options.timeout = @read_timeout
        end
      end
    end
  end
end
