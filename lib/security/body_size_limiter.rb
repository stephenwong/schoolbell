# frozen_string_literal: true

require "stringio"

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
        return too_large(env) if content_length && content_length.to_i > @max_bytes

        input = env["rack.input"]
        return @app.call(env) unless input

        begin
          buffered = read_bounded(input)
        rescue IOError, SystemCallError
          return bad_request(env)
        end
        return too_large(env) if buffered.bytesize > @max_bytes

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

      def too_large(env)
        safe_warn(
          event: "body_too_large",
          message: "Request body exceeded maximum allowed size",
          method: env["REQUEST_METHOD"].to_s,
          path: env["PATH_INFO"].to_s[0, 256]
        )
        dup_response(PAYLOAD_TOO_LARGE)
      end

      def bad_request(env)
        safe_warn(
          event: "body_read_failed",
          message: "Request body could not be read",
          method: env["REQUEST_METHOD"].to_s,
          path: env["PATH_INFO"].to_s[0, 256]
        )
        dup_response(BAD_REQUEST)
      end

      def dup_response(response)
        [response[0], response[1].dup, response[2].dup]
      end

      def safe_warn(**fields)
        @logger&.warn(**fields)
      rescue StandardError
        nil
      end
    end
  end
end
