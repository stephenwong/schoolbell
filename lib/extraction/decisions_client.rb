# frozen_string_literal: true

require "faraday"
require "json"

module SchoolBell
  module Extraction
    class DecisionError < StandardError; end

    class DecisionsClient
      BASE_URL = "https://generativelanguage.googleapis.com"
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 30
      SAFE_RPC_STATUS = /\A[A-Za-z][A-Za-z0-9_]{1,40}\z/

      def initialize(api_key:, model:, quota_breaker:, connection: nil)
        @api_key = api_key
        @model = model
        @quota_breaker = quota_breaker
        @connection = connection || build_connection
      end

      def decide(input:, questions:)
        @quota_breaker.consume!
        serialized_input = input.is_a?(String) ? input : JSON.generate(input)
        payload = { model: @model, input: serialized_input, questions: questions }
        response = post_decisions(payload)
        handle_response(response)
      end

      private

      def build_connection
        Faraday.new(url: BASE_URL) do |f|
          f.options.open_timeout = OPEN_TIMEOUT
          f.options.timeout = READ_TIMEOUT
        end
      end

      def post_decisions(payload)
        @connection.post("/v1beta/decisions") do |req|
          req.headers["Content-Type"] = "application/json"
          req.headers["x-goog-api-key"] = @api_key
          req.body = JSON.generate(payload)
        end
      rescue Faraday::TimeoutError, Net::OpenTimeout, Net::ReadTimeout, Timeout::Error
        raise DecisionError, "Decisions API request timed out"
      rescue Faraday::Error => e
        raise DecisionError, "Decisions API request timed out" if e.cause.is_a?(Timeout::Error)

        raise DecisionError, "Decisions API transport error: #{e.class}"
      end

      def handle_response(response)
        status = response.status
        return parse_response(response.body) if status == 200

        rpc_status = extract_rpc_status(response.body)
        detail = rpc_status ? "HTTP #{status}, #{rpc_status}" : "HTTP #{status}"
        raise DecisionError, "Decisions API error (#{detail})"
      end

      def extract_rpc_status(raw_body)
        parsed = JSON.parse(raw_body.to_s)
        return nil unless parsed.is_a?(Hash) && parsed["error"].is_a?(Hash)

        err = parsed["error"]
        [err["status"], err["type"], err["code"]].find do |val|
          val.is_a?(String) && SAFE_RPC_STATUS.match?(val)
        end
      rescue JSON::ParserError
        nil
      end

      def parse_response(raw_body)
        parsed = JSON.parse(raw_body.to_s)
        raise DecisionError, "Invalid Decisions API response structure" unless parsed.is_a?(Hash)

        answers = parsed["answers"]
        raise DecisionError, "Invalid Decisions API response structure" unless answers.is_a?(Hash)

        answers
      rescue JSON::ParserError
        raise DecisionError, "Invalid JSON in Decisions API response"
      end
    end
  end
end
