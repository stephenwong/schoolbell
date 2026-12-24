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
      # A 304 replaces the headers a cache stored, and a 206 is part of the same
      # file, so both need the headers of a 200.
      CACHEABLE_STATUSES = [200, 206, 304].freeze
      STATIC_CACHE_CONTROL = "public, max-age=3600, s-maxage=86400"
      # Digest-versioned URLs (?v=<sha12>, see StaticAssets.versioned_path)
      # pin immutable content: any content change yields a new URL, and
      # HTML is no-store, so clients always reference the current digest.
      # Only requests whose ?v= matches the serving instance's digest for
      # the path get this header. Any other ?v= is not stored: during a deploy
      # the old version could be asked for the new one's file.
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
        cache_control = cache_control_for(status, path, query_string)
        headers["cache-control"] = cache_control
        headers["pragma"] = NO_CACHE_PRAGMA if cache_control == NO_STORE_CACHE_CONTROL
        [status, headers, body]
      end

      def cache_control_for(status, path, query_string)
        return NO_STORE_CACHE_CONTROL unless CACHEABLE_STATUSES.include?(status) && StaticAssets.serve_path?(path)

        version = requested_version(query_string)
        return STATIC_CACHE_CONTROL if version.nil?
        return VERSIONED_CACHE_CONTROL if version == StaticAssets::DIGESTS[StaticAssets.canonical_path(path)]

        NO_STORE_CACHE_CONTROL
      end

      def requested_version(query_string)
        Array(Rack::Utils.parse_query(query_string)["v"]).first
      rescue Rack::BadRequest
        # RequestGuard lets malformed %-encoding (?v=%zz) through, and it must
        # not turn a valid file into a 500. It is no version we know.
        ""
      end
    end
  end
end
