# frozen_string_literal: true

require_relative "gemini_http_transport"

module SchoolBell
  module Extraction
    class DecisionError < StandardError; end

    class DecisionsClient
      BASE_URL = GeminiHttpTransport::BASE_URL
      OPEN_TIMEOUT = GeminiHttpTransport::OPEN_TIMEOUT
      READ_TIMEOUT = 30
      SAFE_RPC_STATUS = /\A[A-Za-z][A-Za-z0-9_]{1,40}\z/

      def initialize(api_key:, model:, quota_breaker:, connection: nil,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @model = model
        @quota_breaker = quota_breaker
        @transport = GeminiHttpTransport.new(
          api_key: api_key, read_timeout: READ_TIMEOUT, connection: connection, clock: clock
        )
      end

      def decide(input:, questions:, deadline: nil)
        remaining_budget_or_raise(deadline)

        # Serialize and pre-validate before consume! so a payload that cannot
        # be generated (invalid UTF-8, non-finite floats) burns no quota and
        # surfaces as DecisionError for the existing pure-Ruby fallbacks (#18).
        payload = serialize_payload(input, questions)
        @quota_breaker.consume!
        remaining = remaining_budget_or_raise(deadline)

        response = post_decisions(payload, remaining)
        handle_response(response)
      end

      private

      def remaining_budget_or_raise(deadline)
        remaining = @transport.remaining_budget(deadline)
        raise DecisionError, "Decisions API request timed out" if remaining && remaining <= 0

        remaining
      end

      def serialize_payload(input, questions)
        serialized_input = input.is_a?(String) ? input : JSON.generate(input)
        payload = { model: @model, input: serialized_input, questions: questions }
        # Validate-only: the transport regenerates the request body, so this
        # generated string is discarded. Do not remove — it surfaces
        # unserializable payloads before consume! burns quota.
        JSON.generate(payload)
        payload
      rescue JSON::GeneratorError
        raise DecisionError, "Decisions API request serialization failed"
      end

      def post_decisions(payload, remaining = nil)
        @transport.post_gemini_json(path: "/v1beta/decisions", payload: payload, remaining_budget: remaining)
      rescue GeminiHttpTransport::TimeoutFailure
        raise DecisionError, "Decisions API request timed out"
      rescue GeminiHttpTransport::TransportFailure => e
        raise DecisionError, e.message_for("Decisions")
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
          val.is_a?(String) && val.valid_encoding? && SAFE_RPC_STATUS.match?(val)
        end
      rescue JSON::ParserError, ArgumentError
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
