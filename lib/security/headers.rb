# frozen_string_literal: true

require "rack/utils"
require_relative "plain_text_response"
require_relative "safe_log"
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
      # Digest-versioned URLs (?v=<sha12>, see StaticAssets.versioned_path)
      # pin immutable content: any content change yields a new URL, and
      # HTML is no-store, so clients always reference the current digest.
      # Only requests whose ?v= matches the serving instance's digest for
      # the path get this header; everything else keeps the 1-hour cache.
      VERSIONED_CACHE_CONTROL = "public, max-age=31536000, immutable, s-maxage=86400"
      NO_STORE_CACHE_CONTROL = "no-store, private"
      NO_CACHE_PRAGMA = "no-cache"

      def initialize(app, logger: nil)
        @app = app
        @logger = logger
      end

      def call(env)
        status, headers, body = @app.call(env)
        decorate(status, headers.dup, body, env["PATH_INFO"].to_s, env["QUERY_STRING"].to_s)
      rescue StandardError => e
        SafeLog.error_event(@logger, e, event: "middleware_error", message: "Inner middleware raised")
        response = PlainTextResponse.build(500, "Internal Server Error")
        decorate(response[0], response[1], response[2], env["PATH_INFO"].to_s, env["QUERY_STRING"].to_s)
      end

      private

      def decorate(status, headers, body, path, query_string)
        SECURITY_HEADERS.each do |key, value|
          headers[key] = value
        end
        if status == 200 && StaticAssets.serve_path?(path)
          headers["cache-control"] =
            if versioned_match?(path, query_string)
              VERSIONED_CACHE_CONTROL
            else
              STATIC_CACHE_CONTROL
            end
        else
          headers["cache-control"] = NO_STORE_CACHE_CONTROL
          headers["pragma"] = NO_CACHE_PRAGMA
        end
        [status, headers, body]
      end

      def versioned_match?(path, query_string)
        canonical = StaticAssets.canonical_path(path)
        return false if canonical.nil? || query_string.empty?

        digest = StaticAssets::DIGESTS[canonical]
        return false if digest.nil?

        supplied = Rack::Utils.parse_query(query_string)["v"]
        supplied = supplied.first if supplied.is_a?(Array)
        supplied == digest
      rescue Rack::BadRequest
        # Malformed %-encoding (e.g. ?v=%zz): RequestGuard only caps query
        # length/%00 upstream, so a bad encoding must fall through to the
        # 1-hour cache here, never 500 a valid static response.
        false
      end
    end
  end
end
