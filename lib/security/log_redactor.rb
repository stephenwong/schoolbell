# frozen_string_literal: true

require "digest"
require "json"
require "time"

module SchoolBell
  module Security
    class LogRedactor
      EMAIL_PATTERN = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/
      BEARER_PATTERN = %r{(Bearer\s+)[A-Za-z0-9\-._~+/=]+}i
      GOOGLE_API_KEY_PATTERN = /AIza[0-9A-Za-z\-_]{20,}/
      OPENROUTER_API_KEY_PATTERN = /sk-or-[0-9A-Za-z\-_]{20,}/
      GOOGLE_ACCESS_TOKEN_PATTERN = /ya29\.[0-9A-Za-z\-_.]+/
      # Shared base for both secret-name lists; the query pattern adds
      # "code" (query-only) and the KV pattern adds "client_secret"
      # (KV-only). The KV tail order is kept verbatim so
      # CREDENTIAL_KV_PATTERN's source stays byte-identical.
      BASE_SECRET_NAMES = %w[
        access_token refresh_token id_token api_key code_verifier state nonce token key secret password
      ].freeze
      QUERY_SECRET_NAMES = (BASE_SECRET_NAMES.values_at(0, 1, 2, 3) + %w[code] +
                            BASE_SECRET_NAMES.values_at(4, 5, 6, 7, 8, 9, 10)).join("|")
      QUERY_SECRET_PATTERN = Regexp.new(
        "([?&](?:#{QUERY_SECRET_NAMES})=)(?!\\[REDACTED)[^&\\s]+", Regexp::IGNORECASE
      )
      CREDENTIAL_KV_NAMES = (BASE_SECRET_NAMES.values_at(0, 1, 2, 3) + %w[client_secret] +
                             BASE_SECRET_NAMES.values_at(4, 10, 9, 7, 6, 5, 8)).join("|")
      CREDENTIAL_KV_PATTERN = Regexp.new(
        "\\b(#{CREDENTIAL_KV_NAMES})\\s*=\\s*(?!\\[REDACTED)[^\\s&,;]+", Regexp::IGNORECASE
      )
      MAX_DEPTH = 50
      REDACTED_KEYS = Set.new(%w[
                                email emails token access_token refresh_token id_token
                                authorization x-goog-api-key x_goog_api_key cookie set-cookie set_cookie
                                raw_pdf pdf_text secret password client_secret code code_verifier state nonce
                                api_key encrypted_refresh_token user_sub sub
                              ]).freeze

      def initialize(io: $stdout)
        @io = io
      end

      def info(event:, message:, **fields)
        emit(severity: "INFO", event: event, message: message, **fields)
      end

      def warn(event:, message:, **fields)
        emit(severity: "WARNING", event: event, message: message, **fields)
      end

      def error(event:, message:, **fields)
        emit(severity: "ERROR", event: event, message: message, **fields)
      end

      def self.hash_sub(sub)
        return nil if sub.nil? || sub.to_s.empty?

        Digest::SHA256.hexdigest(sub.to_s)[0, 16]
      end

      private

      def emit(severity:, event:, message:, **fields)
        request_id = fields.delete(:request_id)
        user_sub = fields.delete(:user_sub)
        payload = {
          severity: severity,
          timestamp: Time.now.utc.iso8601(3),
          event: redact_string(event),
          message: redact_string(message)
        }
        payload[:request_id] = redact_string(request_id) if request_id
        payload[:user_sub_hash] = self.class.hash_sub(user_sub) if user_sub

        fields.each do |key, value|
          normalized_key = normalize_string(key)
          payload[normalized_key] = sanitize_value(normalized_key, value)
        end

        line = JSON.generate(payload)
        begin
          @io.puts(line)
        rescue StandardError
          begin
            $stderr.puts(line) unless @io.equal?($stderr) # rubocop:disable Style/StderrPuts
          rescue StandardError
            nil
          end
        end
      end

      def sanitize_value(key, value, depth = 0, stack = {}.compare_by_identity)
        return "[REDACTED]" if REDACTED_KEYS.include?(key.downcase) || REDACTED_KEYS.include?(canonical_key(key))

        case value
        when Hash then sanitize_hash(value, depth, stack)
        when Array then sanitize_array(key, value, depth, stack)
        when String then redact_string(value)
        when Numeric then value.finite? ? value : value.to_s
        when TrueClass, FalseClass, NilClass then value
        else redact_string(value.to_s)
        end
      end

      def sanitize_hash(value, depth, stack)
        with_cycle_guard(value, depth, stack) do
          value.each_with_object({}) do |(k, v), acc|
            nested_key = normalize_string(k)
            acc[nested_key] = sanitize_value(nested_key, v, depth + 1, stack)
          end
        end
      end

      def sanitize_array(key, value, depth, stack)
        with_cycle_guard(value, depth, stack) do
          value.map { |item| sanitize_value(key, item, depth + 1, stack) }
        end
      end

      # Depth is checked before circularity; the shared identity stack is
      # passed through unchanged (never reallocated) by every caller.
      def with_cycle_guard(value, depth, stack)
        return "[TRUNCATED]" if depth > MAX_DEPTH
        return "[CIRCULAR]" if stack.key?(value)

        begin
          stack[value] = true
          yield
        ensure
          stack.delete(value)
        end
      end

      def canonical_key(key)
        key.to_s.strip
           .gsub(/([a-z0-9])([A-Z])/, '\1_\2')
           .gsub(/[\s.-]+/, "_")
           .downcase
      end

      def normalize_string(value)
        text = value.to_s
        text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
        text = transcode_to_utf8(text) unless text.encoding == Encoding::UTF_8
        text.valid_encoding? ? text : text.scrub("")
      end

      def transcode_to_utf8(text)
        text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "")
      rescue StandardError
        text.dup.force_encoding(Encoding::UTF_8).scrub("")
      end

      def redact_string(str)
        normalize_string(str)
          .gsub(EMAIL_PATTERN, "[REDACTED_EMAIL]")
          .gsub(BEARER_PATTERN, '\1[REDACTED_TOKEN]')
          .gsub(GOOGLE_API_KEY_PATTERN, "[REDACTED_API_KEY]")
          .gsub(OPENROUTER_API_KEY_PATTERN, "[REDACTED_API_KEY]")
          .gsub(GOOGLE_ACCESS_TOKEN_PATTERN, "[REDACTED_TOKEN]")
          .gsub(QUERY_SECRET_PATTERN, '\1[REDACTED]')
          .gsub(CREDENTIAL_KV_PATTERN) { "#{Regexp.last_match(1)}=[REDACTED]" }
      end
    end
  end
end
