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
        "referrer-policy" => "no-referrer",
        "permissions-policy" => "camera=(), microphone=(), geolocation=(), payment=()",
        "cross-origin-opener-policy" => "same-origin",
        "cross-origin-resource-policy" => "same-origin"
      }.freeze

      STATIC_PATH_PREFIXES = %w[/css/ /js/ /images/ /htmx.min.js].freeze

      def initialize(app)
        @app = app
      end

      def call(env)
        status, headers, body = @app.call(env)
        STATIC_HEADERS.each do |key, value|
          headers[key] = value
        end
        path = env["PATH_INFO"].to_s
        unless STATIC_PATH_PREFIXES.any? { |prefix| path.start_with?(prefix) }
          headers["cache-control"] = "no-store, private"
          headers["pragma"] = "no-cache"
        end
        [status, headers, body]
      end
    end
  end
end
