# frozen_string_literal: true

require "faraday"
require "json"
require "timeout"

module SchoolBell
  module Extraction
    # Sends one request to OpenRouter, which passes it to a company that hosts the model.
    class OpenRouterTransport
      BASE_URL = "https://openrouter.ai"
      OPEN_TIMEOUT = 10
      # Hosts that keep requests to train their models are refused.
      HOST_RULES = { data_collection: "deny" }.freeze

      class TimeoutFailure < StandardError; end
      class ConnectionFailure < StandardError; end

      def initialize(api_key:, connection: nil)
        @api_key = api_key
        @connection = connection || Faraday.new(url: BASE_URL)
      end

      # `seconds` limits the whole request. The connection's own limits are for each
      # step of it, and a slow answer can take many steps. They are longer, because two
      # that end together can both go off, and the second stops whatever runs next.
      def post_json(path, payload, seconds:)
        step_limit = seconds + 1
        Timeout.timeout(seconds) do
          @connection.post(path) do |request|
            request.options.open_timeout = seconds > OPEN_TIMEOUT + 1 ? OPEN_TIMEOUT : step_limit
            request.options.timeout = step_limit
            request.headers["Content-Type"] = "application/json"
            request.headers["Authorization"] = "Bearer #{@api_key}"
            request.body = JSON.generate(payload)
          end
        end
      rescue Faraday::TimeoutError, Timeout::Error
        raise TimeoutFailure, "request timed out"
      rescue Faraday::Error => e
        raise TimeoutFailure, "request timed out" if e.cause.is_a?(Timeout::Error)

        raise ConnectionFailure, "transport error: #{e.class}"
      end

      # What a reply says about itself, for the log. Never any of its text.
      def self.facts(body)
        usage = body["usage"].is_a?(Hash) ? body["usage"] : {}
        { host: host(body), model: body["model"], cost_usd: usage["cost"],
          prompt_tokens: usage["prompt_tokens"] || usage["input_tokens"],
          completion_tokens: usage["completion_tokens"] || usage["output_tokens"] }.compact
      end

      # The company that ran the model, or that failed to.
      def self.host(body)
        error = body["error"]
        metadata = error["metadata"] if error.is_a?(Hash)
        name = body["provider"] || (metadata["provider_name"] if metadata.is_a?(Hash))
        name if name.is_a?(String)
      end

      # The reply as a Hash, which is empty when it isn't one.
      def self.parse(raw_body)
        body = JSON.parse(raw_body.to_s)
        body.is_a?(Hash) ? body : {}
      rescue JSON::ParserError
        {}
      end
    end
  end
end
