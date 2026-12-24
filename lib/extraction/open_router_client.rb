# frozen_string_literal: true

require "base64"
require "date"
require "json"
require "securerandom"
require_relative "errors"
require_relative "open_router_transport"
require_relative "prompt"
require_relative "schema"

module SchoolBell
  module Extraction
    # Reads a newsletter with any model that OpenRouter offers.
    class OpenRouterClient
      BASE_URL = OpenRouterTransport::BASE_URL
      PATH = "/api/v1/chat/completions"
      TRY_SECONDS = 30
      MAX_TRIES = 2
      # Reading takes 9 to 22 seconds, so a second try with less time than this would
      # nearly always be wasted.
      MIN_RETRY_SECONDS = 15
      DEFAULT_BUSY_DELAY_SECONDS = 1.0
      # Thinking counts towards the answer. The longest so far was 9,700 tokens.
      MAX_ANSWER_TOKENS = 32_000
      BUSY = 429
      REQUEST_TIMEOUT = 408

      # `effort` is how long the model thinks. Leave out `temperature` for a model that
      # refuses it.
      # rubocop:disable-next Metrics/ParameterLists
      def initialize(api_key:, model:, quota_breaker:, effort: "high", temperature: 0.1,
                     prompt: Prompt::EXTRACTION, logger: nil, connection: nil, try_seconds: TRY_SECONDS,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                     sleeper: ->(seconds) { sleep(seconds) })
        @model = model
        @prompt = prompt
        @quota_breaker = quota_breaker
        @settings = { reasoning: ({ effort: effort } if effort), temperature: temperature }.compact
        @logger = logger
        @try_seconds = try_seconds
        @clock = clock
        @sleeper = sleeper
        @transport = OpenRouterTransport.new(api_key: api_key, connection: connection)
      end

      def extract(newsletter_text, images: [], deadline: nil, issue_date: nil)
        payload = build_payload(newsletter_text, images: images, issue_date: issue_date)
        tries = 0
        begin
          tries += 1
          try_once(payload, deadline)
        rescue RetryableError => e
          raise ExtractionError, e.message unless tries < MAX_TRIES && time_to_retry?(e, deadline)

          @sleeper.call(e.wait) if e.wait.positive?
          payload = avoiding(payload, e.host)
          retry
        end
      end

      private

      class RetryableError < StandardError
        attr_reader :host, :wait

        def initialize(message, host: nil, wait: 0)
          super(message)
          @host = host
          @wait = wait
        end
      end
      private_constant :RetryableError

      def try_once(payload, deadline)
        seconds_for_try(deadline)
        @quota_breaker.consume!
        # Checked again, because counting the call takes time too.
        seconds = seconds_for_try(deadline)
        started = @clock.call
        response = @transport.post_json(PATH, payload, seconds: seconds)
        read_reply(response, started)
      rescue OpenRouterTransport::TimeoutFailure
        log_try("timeout", started)
        raise RetryableError, "OpenRouter request timed out"
      rescue OpenRouterTransport::ConnectionFailure => e
        log_try("connection error", started)
        raise RetryableError, "OpenRouter #{e.message}"
      end

      def seconds_for_try(deadline)
        return @try_seconds unless deadline

        left = deadline - @clock.call
        raise ExtractionError, "OpenRouter request timed out" unless left.positive?

        [@try_seconds, left].min
      end

      def time_to_retry?(error, deadline)
        deadline.nil? || deadline - @clock.call - error.wait >= MIN_RETRY_SECONDS
      end

      # The host that failed can still be busy or broken a moment later.
      def avoiding(payload, host)
        host ? payload.merge(provider: payload[:provider].merge(ignore: [host])) : payload
      end

      def read_reply(response, started)
        body = OpenRouterTransport.parse(response.body)
        choice = first_choice(body)
        code = error_code(response.status, body, choice)
        finish = choice["finish_reason"]
        outcome = finish == "stop" ? "ok" : finish.to_s
        log_try(code ? "HTTP #{code}" : outcome, started, body)
        raise_error(code, response, body) if code
        raise ExtractionError, "OpenRouter answer was cut off" if finish == "length"
        raise ExtractionError, "OpenRouter answer was blocked" if finish == "content_filter"

        parse_answer(choice)
      end

      def first_choice(body)
        choice = body["choices"].first if body["choices"].is_a?(Array)
        choice.is_a?(Hash) ? choice : {}
      end

      # A host can fail after OpenRouter has already answered 200.
      def error_code(status, body, choice)
        return status unless status == 200

        error = body["error"] || choice["error"]
        code = error["code"] if error.is_a?(Hash)
        return code.is_a?(Integer) ? code : 502 if error || choice["finish_reason"] == "error"

        nil
      end

      def raise_error(code, response, body)
        unless code >= 500 || [BUSY, REQUEST_TIMEOUT].include?(code)
          raise ExtractionError, "OpenRouter client error (HTTP #{code})"
        end

        raise RetryableError.new("OpenRouter error (HTTP #{code})", host: OpenRouterTransport.host(body),
                                                                    wait: code == BUSY ? busy_delay(response) : 0)
      end

      def busy_delay(response)
        seconds = Float(response.headers["Retry-After"].to_s, exception: false)
        seconds&.finite? && !seconds.negative? ? seconds : DEFAULT_BUSY_DELAY_SECONDS
      end

      def parse_answer(choice)
        message = choice["message"]
        answer = JSON.parse((message["content"] if message.is_a?(Hash)).to_s)
        raise ExtractionError, "Invalid OpenRouter response structure" unless answer.is_a?(Hash)

        answer
      rescue JSON::ParserError
        raise ExtractionError, "Invalid JSON in OpenRouter response"
      end

      def log_try(outcome, started, body = {})
        @logger&.info(event: "ai_call", message: "Newsletter read by AI", outcome: outcome,
                      seconds: (@clock.call - started).round(1), **OpenRouterTransport.facts(body))
      end

      def build_payload(newsletter_text, images: [], issue_date: nil)
        {
          model: @model, **@settings, max_tokens: MAX_ANSWER_TOKENS,
          messages: [{ role: "system", content: @prompt },
                     { role: "user", content: [{ type: "text", text: marked_text(newsletter_text, issue_date) },
                                               *Array(images).map { |image| image_part(image) }] }],
          response_format: { type: "json_schema",
                             json_schema: { name: "newsletter", strict: true, schema: ANSWER_FORMAT } },
          provider: { **OpenRouterTransport::HOST_RULES, require_parameters: true }
        }
      end

      # The random marker stops a newsletter from faking the end of its own text.
      def marked_text(newsletter_text, issue_date)
        marker = SecureRandom.hex(8)
        issued = "Newsletter date: #{issue_date}\n" if issue_date
        "Current date: #{Date.today.iso8601}\n#{issued}\n" \
          "--- BEGIN NEWSLETTER DATA (#{marker}) ---\n" \
          "#{newsletter_text}\n" \
          "--- END NEWSLETTER DATA (#{marker}) ---"
      end

      def image_part(image)
        { type: "image_url",
          image_url: { url: "data:#{image[:mime_type]};base64,#{Base64.strict_encode64(image[:data])}" } }
      end

      # The strict form needs standard type names and every field listed as required. A
      # field that can be blank says so in its type instead.
      def self.strict(schema)
        type = schema["type"].downcase
        strict = { "type" => schema["nullable"] ? [type, "null"] : type }
        strict["items"] = strict(schema["items"]) if schema["items"]
        return strict unless type == "object"

        strict.merge("properties" => schema["properties"].transform_values { |field| strict(field) },
                     "required" => schema["properties"].keys, "additionalProperties" => false)
      end
      private_class_method :strict

      ANSWER_FORMAT = strict(Schema::RESPONSE_SCHEMA).freeze
      private_constant :ANSWER_FORMAT
    end
  end
end
