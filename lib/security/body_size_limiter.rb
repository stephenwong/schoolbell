# frozen_string_literal: true

require "stringio"

module SchoolBell
  module Security
    class BodySizeLimiter
      MAX_BYTES = 64 * 1024
      BODY_METHODS = %w[POST PUT PATCH DELETE].freeze
      PAYLOAD_TOO_LARGE = [413, { "content-type" => "text/plain" }, ["Payload Too Large"]].freeze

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

        buffered = input.read(@max_bytes + 1) || ""
        return too_large(env) if buffered.bytesize > @max_bytes

        env["rack.input"] = StringIO.new(buffered)
        @app.call(env)
      end

      private

      def too_large(env)
        @logger&.warn(
          event: "body_too_large",
          message: "Request body exceeded maximum allowed size",
          method: env["REQUEST_METHOD"].to_s,
          path: env["PATH_INFO"].to_s[0, 256]
        )
        PAYLOAD_TOO_LARGE
      end
    end
  end
end
