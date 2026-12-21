# frozen_string_literal: true

require_relative "static_assets"

module SchoolBell
  module Security
    class Headers
      CSP = [
        "default-src 'self'",
        "frame-ancestors 'none'",
        "frame-src 'none'",
        "worker-src 'none'",
        "media-src 'none'",
        "manifest-src 'none'",
        "base-uri 'none'",
        "form-action 'self'",
        "object-src 'none'",
        "script-src 'self'",
        "upgrade-insecure-requests"
      ].join("; ").freeze

      SECURITY_HEADERS = {
        "content-security-policy" => CSP,
        "strict-transport-security" => "max-age=63072000; includeSubDomains",
        "x-frame-options" => "DENY",
        "x-content-type-options" => "nosniff",
        "x-permitted-cross-domain-policies" => "none",
        "referrer-policy" => "no-referrer",
        "permissions-policy" => "camera=(), microphone=(), geolocation=(), payment=()",
        "cross-origin-opener-policy" => "same-origin",
        "cross-origin-resource-policy" => "same-origin"
      }.freeze
      STATIC_CACHE_CONTROL = "public, max-age=3600, s-maxage=86400"
      NO_STORE_CACHE_CONTROL = "no-store, private"
      NO_CACHE_PRAGMA = "no-cache"

      def initialize(app)
        @app = app
      end

      def call(env)
        status, headers, body = @app.call(env)
        SECURITY_HEADERS.each do |key, value|
          headers[key] = value
        end
        path = env["PATH_INFO"].to_s
        if status == 200 && StaticAssets.include?(path)
          headers["cache-control"] = STATIC_CACHE_CONTROL
        else
          headers["cache-control"] = NO_STORE_CACHE_CONTROL
          headers["pragma"] = NO_CACHE_PRAGMA
        end
        [status, headers, body]
      end
    end
  end
end
