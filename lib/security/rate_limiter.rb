# frozen_string_literal: true

require "rack/attack"
require_relative "client_ip"
require_relative "memory_store"
require_relative "plain_text_response"
require_relative "safe_log"
require_relative "static_assets"
require_relative "rate_limit_guard"

module SchoolBell
  module Security
    module RateLimiter # rubocop:disable Metrics/ModuleLength
      SCANNER_PREFIXES = %w[
        /.env /.git /.aws /wp-admin /wp-login.php /phpmyadmin /phpinfo /xmlrpc.php /actuator /cgi-bin
      ].freeze
      SCANNER_SEGMENT_PREFIXES = SCANNER_PREFIXES.map { |prefix| prefix.delete_prefix("/") }.freeze
      SCANNER_SUFFIXES = %w[.php .asp .aspx .jsp .sql .bak].freeze
      SCANNER_BASENAMES = %w[config.json].freeze
      THROTTLE_PERIOD_SECONDS = 60
      GLOBAL_IP_LIMIT = 120
      STATIC_IP_LIMIT = 300
      AUTH_IP_LIMIT = 20
      ADMIN_SETTINGS_IP_LIMIT = 20
      ADMIN_INGEST_IP_LIMIT = 30
      DEMO_NOTICES_IP_LIMIT = 30
      ADMIN_NOTICES_IP_LIMIT = 60
      ADMIN_ROUTINES_IP_LIMIT = 60
      SCANNER_WINDOW_SECONDS = 60
      SCANNER_BAN_THRESHOLD = 3
      SCANNER_BAN_TTL_SECONDS = 900
      RETRY_AFTER_FALLBACK_SECONDS = 60
      CONFIGURE_MUTEX = Mutex.new

      # Counts in this process, not the shared store: a page loads ~25 static
      # files at once, and one Firestore counter cannot take that (ADR-024).
      class LocalThrottle < Rack::Attack::Throttle
        attr_reader :cache

        def initialize(...)
          super
          @cache = Rack::Attack::Cache.new(store: MemoryStore.new)
        end
      end

      def self.normalized_path(req)
        req.path.to_s.squeeze("/")
      end

      def self.static_request?(req)
        (req.get? || req.head?) && StaticAssets.include?(normalized_path(req))
      end

      def self.scanner_probe?(req)
        path = normalized_path(req).downcase
        query = req.env["QUERY_STRING"].to_s.downcase
        return true if path.include?("..") || path.include?("%00") || query.include?("%00")

        segments = path.split("/").reject(&:empty?)
        segments.any? { |segment| scanner_segment?(segment) }
      end

      def self.scanner_segment?(segment)
        SCANNER_SEGMENT_PREFIXES.any? { |prefix| segment.start_with?(prefix) } ||
          SCANNER_BASENAMES.include?(segment) ||
          SCANNER_SUFFIXES.any? { |suffix| segment.end_with?(suffix) }
      end
      private_class_method :scanner_segment?

      def self.safe_warn(logger, **fields)
        SafeLog.warn(logger, **fields)
      end

      def self.retry_after_seconds(match_data)
        period = (match_data[:period] || RETRY_AFTER_FALLBACK_SECONDS).to_i
        return RETRY_AFTER_FALLBACK_SECONDS unless period.positive?

        epoch_time = match_data[:epoch_time]
        return period if epoch_time.nil?

        (period - (epoch_time.to_i % period)).clamp(1, period)
      end

      # Last configure! wins: different arguments clear and re-register the
      # global Rack::Attack rules under CONFIGURE_MUTEX, while an exactly
      # identical re-configure is a no-op and intentionally does not clear
      # external mutations made since the previous configure! (#33).
      def self.configure!(store: MemoryStore.new, trusted_hops: 1, trusted_proxy_cidrs: [], # rubocop:disable Metrics/ParameterLists, Metrics/AbcSize
                          scanner_ban_enabled: true, logger: nil, log_left_steps: false)
        cidrs_snapshot = Array(trusted_proxy_cidrs).map { |cidr| cidr.to_s.dup.freeze }.freeze
        fingerprint = [store, logger, trusted_hops, cidrs_snapshot, scanner_ban_enabled, log_left_steps]
        CONFIGURE_MUTEX.synchronize do
          return if configure_fingerprint_match?(fingerprint)

          @configure_fingerprint = nil # A failed re-registration must not leave a stale fingerprint.
          Rack::Attack.cache.store = store
          Rack::Attack.throttles.clear
          Rack::Attack.blocklists.clear
          Rack::Attack.safelists.clear
          Rack::Attack.tracks.clear
          Rack::Attack.configuration.anonymous_blocklists.clear
          Rack::Attack.configuration.anonymous_safelists.clear

          # /healthz probes bypass throttles, scanner bans, and the store
          # entirely (#44): safelists are checked first by Rack::Attack.
          Rack::Attack.safelist("healthz") { |req| normalized_path(req) == "/healthz" }

          networks = ClientIp.trusted_proxy_networks(cidrs_snapshot)
          resolver = lambda do |req|
            ClientIp.client_ip_from_networks(req, trusted_hops, networks, logger: log_left_steps ? logger : nil)
          end
          configure_throttles(resolver)
          configure_scanner_ban(resolver, store) if scanner_ban_enabled
          configure_responders(logger)
          @configure_fingerprint = fingerprint.freeze
        end
      end

      def self.configure_fingerprint_match?(candidate)
        fingerprint = @configure_fingerprint
        !fingerprint.nil? &&
          fingerprint[0].equal?(candidate[0]) && fingerprint[1].equal?(candidate[1]) &&
          fingerprint[2..] == candidate[2..]
      end
      private_class_method :configure_fingerprint_match?

      def self.configure_throttles(resolver)
        Rack::Attack.throttle("global/ip", limit: GLOBAL_IP_LIMIT, period: THROTTLE_PERIOD_SECONDS) do |req|
          resolver.call(req) unless static_request?(req)
        end

        static_options = { limit: STATIC_IP_LIMIT, period: THROTTLE_PERIOD_SECONDS }
        Rack::Attack.throttles["static/ip"] = LocalThrottle.new("static/ip", static_options) do |req|
          resolver.call(req) if static_request?(req)
        end

        Rack::Attack.throttle("auth/ip", limit: AUTH_IP_LIMIT, period: THROTTLE_PERIOD_SECONDS) do |req|
          next unless normalized_path(req).start_with?("/auth")

          resolver.call(req)
        end

        register_post_throttle("admin_settings/ip", "/settings", limit: ADMIN_SETTINGS_IP_LIMIT, resolver: resolver)
        register_post_throttle("admin_ingest/ip", "/newsletters", limit: ADMIN_INGEST_IP_LIMIT, resolver: resolver)
        register_post_throttle("demo_notices/ip", "/demo/notices", limit: DEMO_NOTICES_IP_LIMIT, resolver: resolver)
        register_post_throttle("admin_notices/ip", "/notices", limit: ADMIN_NOTICES_IP_LIMIT, resolver: resolver)
        register_post_throttle("admin_routines/ip", "/routines", limit: ADMIN_ROUTINES_IP_LIMIT, resolver: resolver)
      end

      def self.configure_scanner_ban(resolver, store)
        # Anchored-window replacement for Rack::Attack::Fail2Ban (#106):
        # Fail2Ban's count key includes the epoch bucket, so probes paced
        # across a minute boundary never accumulate. Here the count is
        # anchored to the first probe (the store preserves a live entry's
        # expiry on increment) with an explicit 60s TTL; the ban key stays
        # Fail2Ban-compatible so `banned?` and pre-existing bans still read.
        Rack::Attack.blocklist("scanner/fail2ban") do |req|
          # Public files must load without Firestore, so they skip the ban read.
          next false if static_request?(req)

          ip = resolver.call(req)
          discriminator = "scanner:#{ip}"
          next true if Rack::Attack::Fail2Ban.banned?(discriminator)

          if scanner_probe?(req)
            count = store.increment("rack::attack:fail2ban:count:#{discriminator}", 1,
                                    expires_in: SCANNER_WINDOW_SECONDS)
            if count.to_i >= SCANNER_BAN_THRESHOLD
              Rack::Attack.cache.write("fail2ban:ban:#{discriminator}", 1, SCANNER_BAN_TTL_SECONDS)
            end
            true
          end
        end
      end

      def self.configure_responders(logger)
        log_responder = lambda do |req, event:, message:|
          SafeLog.warn(
            logger,
            event: event,
            message: message,
            matched: req.env["rack.attack.matched"],
            path: normalized_path(req)[0, 256],
            method: req.request_method
          )
        end

        Rack::Attack.throttled_responder = lambda do |req|
          match_data = req.env["rack.attack.match_data"] || {}
          log_responder.call(req, event: "rate_limit_triggered", message: "Rate limit triggered")
          PlainTextResponse.build(
            429, "Too Many Requests", headers: { "retry-after" => retry_after_seconds(match_data).to_s }
          )
        end

        Rack::Attack.blocklisted_responder = lambda do |req|
          log_responder.call(req, event: "scanner_banned", message: "Request blocked by scanner fail2ban")
          PlainTextResponse.build(403, "Forbidden")
        end
      end

      def self.register_post_throttle(name, prefix, limit:, resolver:)
        Rack::Attack.throttle(name, limit: limit, period: THROTTLE_PERIOD_SECONDS) do |req|
          next unless req.post? && normalized_path(req).start_with?(prefix)

          resolver.call(req)
        end
      end
    end
  end
end
