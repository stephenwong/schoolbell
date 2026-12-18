# frozen_string_literal: true

module SchoolBell
  module Security
    class Headers
      CSP = [
        "default-src 'self'",
        "frame-ancestors 'none'",
        "base-uri 'none'",
        "form-action 'self'",
        "object-src 'none'",
        "script-src 'self'"
      ].join("; ").freeze

      STATIC_HEADERS = {
        "content-security-policy" => CSP,
        "strict-transport-security" => "max-age=63072000; includeSubDomains",
        "x-frame-options" => "DENY",
        "x-content-type-options" => "nosniff",
        "referrer-policy" => "no-referrer"
      }.freeze

      def initialize(app)
        @app = app
      end

      def call(env)
        status, headers, body = @app.call(env)
        STATIC_HEADERS.each do |key, value|
          headers[key] = value
        end
        [status, headers, body]
      end
    end
  end
end
