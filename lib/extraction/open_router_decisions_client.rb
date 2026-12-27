# frozen_string_literal: true

require "json"
require_relative "errors"
require_relative "open_router_transport"

module SchoolBell
  module Extraction
    # Asks a scoring model on OpenRouter about duplicates. It never tries twice, because
    # the app has its own rules to fall back on.
    class OpenRouterDecisionsClient
      BASE_URL = OpenRouterTransport::BASE_URL
      PATH = "/api/v1/decisions"
      TRY_SECONDS = 30

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(api_key:, model:, quota_breaker:, logger: nil, connection: nil,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @model = model
        @quota_breaker = quota_breaker
        @logger = logger
        @clock = clock
        @transport = OpenRouterTransport.new(api_key: api_key, connection: connection)
      end

      def decide(input:, questions:, deadline: nil)
        seconds_left(deadline)
        payload = build_payload(input, questions)
        @quota_breaker.consume!
        # Checked again, because counting the call takes time too.
        seconds = seconds_left(deadline)
        started = @clock.call
        read_reply(@transport.post_json(PATH, payload, seconds: seconds), started)
      rescue OpenRouterTransport::TimeoutFailure, OpenRouterTransport::ConnectionFailure => e
        # The same words as OpenRouterClient, which evals/lib/tries.rb looks for.
        log_call(e.is_a?(OpenRouterTransport::ConnectionFailure) ? "connection error" : e.message, started)
        raise DecisionError, "Decisions #{e.message}"
      end

      private

      def seconds_left(deadline)
        return TRY_SECONDS unless deadline

        left = deadline - @clock.call
        raise DecisionError, "Decisions request timed out" unless left.positive?

        [TRY_SECONDS, left].min
      end

      # Written out here to find text that can't be sent before the call is counted.
      def build_payload(input, questions)
        state = input.is_a?(String) ? input : JSON.generate(input)
        payload = { model: @model, state: state, questions: questions, provider: OpenRouterTransport::HOST_RULES }
        JSON.generate(payload)
        payload
      rescue JSON::GeneratorError
        raise DecisionError, "Decisions request serialization failed"
      end

      def read_reply(response, started)
        body = OpenRouterTransport.parse(response.body)
        answers = body["answers"]
        ok = response.status == 200 && answers.is_a?(Hash)
        log_call(ok ? "ok" : "HTTP #{response.status}", started, body)
        raise DecisionError, "Decisions request failed (HTTP #{response.status})" unless response.status == 200
        raise DecisionError, "Invalid decisions response structure" unless ok

        answers
      end

      def log_call(outcome, started, body = {})
        @logger&.info(event: "ai_call", message: "Duplicates checked by AI", outcome: outcome,
                      seconds: (@clock.call - started).round(1), **OpenRouterTransport.facts(body))
      end
    end
  end
end
