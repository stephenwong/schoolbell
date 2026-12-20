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
      GOOGLE_ACCESS_TOKEN_PATTERN = /ya29\.[0-9A-Za-z\-_.]+/
      REDACTED_KEYS = Set.new(%w[
                                email emails token access_token refresh_token id_token
                                authorization x-goog-api-key cookie set-cookie raw_pdf pdf_text
                                secret password client_secret code code_verifier state nonce
                                api_key encrypted_refresh_token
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
          event: event.to_s,
          message: redact_string(message.to_s)
        }
        payload[:request_id] = request_id if request_id
        payload[:user_sub_hash] = self.class.hash_sub(user_sub) if user_sub

        fields.each do |key, value|
          payload[key] = sanitize_value(key.to_s, value)
        end

        @io.puts(JSON.generate(payload))
      end

      def sanitize_value(key, value)
        return "[REDACTED]" if REDACTED_KEYS.include?(key.downcase)

        case value
        when Hash
          value.each_with_object({}) do |(k, v), acc|
            acc[k] = sanitize_value(k.to_s, v)
          end
        when Array
          value.map { |item| sanitize_value(key, item) }
        when String
          redact_string(value)
        when Numeric, TrueClass, FalseClass, NilClass
          value
        else
          redact_string(value.to_s)
        end
      end

      def redact_string(str)
        str.gsub(EMAIL_PATTERN, "[REDACTED_EMAIL]")
           .gsub(BEARER_PATTERN, '\1[REDACTED_TOKEN]')
           .gsub(GOOGLE_API_KEY_PATTERN, "[REDACTED_API_KEY]")
           .gsub(GOOGLE_ACCESS_TOKEN_PATTERN, "[REDACTED_TOKEN]")
      end
    end
  end
end
