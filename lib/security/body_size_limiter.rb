# frozen_string_literal: true

require "stringio"
require_relative "plain_text_response"
require_relative "safe_log"

module SchoolBell
  module Security
    class BodySizeLimiter
      MAX_BYTES = 64 * 1024
      BODY_METHODS = %w[POST PUT PATCH DELETE].freeze
      PAYLOAD_TOO_LARGE = [413, { "content-type" => "text/plain" }.freeze, ["Payload Too Large"].freeze].freeze
      BAD_REQUEST = [400, { "content-type" => "text/plain" }.freeze, ["Bad Request"].freeze].freeze

      def initialize(app, max_bytes: MAX_BYTES, logger: nil)
        @app = app
        @max_bytes = max_bytes
        @logger = logger
      end

      def call(env)
        return @app.call(env) unless BODY_METHODS.include?(env["REQUEST_METHOD"])

        content_length = env["CONTENT_LENGTH"]
        if content_length && content_length.to_i > @max_bytes
          return reject(env, PAYLOAD_TOO_LARGE, event: "body_too_large",
                                                message: "Request body exceeded maximum allowed size")
        end

        input = env["rack.input"]
        return @app.call(env) unless input

        begin
          buffered = read_bounded(input)
        rescue IOError, SystemCallError
          return reject(env, BAD_REQUEST, event: "body_read_failed",
                                          message: "Request body could not be read")
        end
        if buffered.bytesize > @max_bytes
          return reject(env, PAYLOAD_TOO_LARGE, event: "body_too_large",
                                                message: "Request body exceeded maximum allowed size")
        end

        env["rack.input"] = StringIO.new(buffered)
        @app.call(env)
      end

      private

      def read_bounded(input)
        buffered = +""
        limit = @max_bytes + 1
        while buffered.bytesize < limit
          chunk = input.read(limit - buffered.bytesize)
          break if chunk.nil? || chunk.empty?

          buffered << chunk
        end
        buffered
      end

      def reject(env, response, event:, message:)
        SafeLog.warn(
          @logger,
          event: event,
          message: message,
          method: env["REQUEST_METHOD"].to_s,
          path: env["PATH_INFO"].to_s[0, 256]
        )
        PlainTextResponse.dup_response(response)
      end
    end
  end
end
