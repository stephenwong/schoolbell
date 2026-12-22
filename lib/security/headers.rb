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

      def initialize(app, logger: nil)
        @app = app
        @logger = logger
      end

      def call(env)
        status, headers, body = @app.call(env)
        decorate(status, headers.dup, body, env["PATH_INFO"].to_s)
      rescue StandardError => e
        safe_log(e)
        decorate(500, { "content-type" => "text/plain" }, ["Internal Server Error"], env["PATH_INFO"].to_s)
      end

      private

      def decorate(status, headers, body, path)
        SECURITY_HEADERS.each do |key, value|
          headers[key] = value
        end
        if status == 200 && StaticAssets.include?(path)
          headers["cache-control"] = STATIC_CACHE_CONTROL
        else
          headers["cache-control"] = NO_STORE_CACHE_CONTROL
          headers["pragma"] = NO_CACHE_PRAGMA
        end
        [status, headers, body]
      end

      def safe_log(error)
        @logger&.error(
          event: "middleware_error",
          message: "Inner middleware raised",
          error_class: error.class.name
        )
      rescue StandardError
        nil
      end
    end
  end
end
