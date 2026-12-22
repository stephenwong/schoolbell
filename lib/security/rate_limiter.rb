# frozen_string_literal: true

require "ipaddr"
require "rack/attack"
require_relative "memory_store"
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

      def self.client_ip(req, trusted_hops: 1, trusted_proxy_cidrs: [], logger: nil)
        client_ip_from_networks(req, trusted_hops, trusted_proxy_networks(trusted_proxy_cidrs), logger: logger)
      end

      def self.client_ip_from_networks(req, trusted_hops, networks, logger: nil)
        hops = [trusted_hops.to_i, 1].max
        ips = rightmost_ips(req, hops)
        return req.ip if ips.empty?

        steps = left_steps(ips, hops, networks)
        if steps.positive?
          safe_info(
            logger,
            event: "client_ip_left_step",
            message: "Trusted proxy left-step applied to client IP",
            rightmost_ip: ips.first.to_s,
            resolved_ip: ips[steps].to_s
          )
        end
        ips[steps].to_s
      end

      # Reverse-iterate stopping once enough parseable entries are found
      # (rightmost first): only the rightmost `hops` entries can influence
      # the result, so a crafted XFF with thousands of entries costs O(hops)
      # parses instead of O(entries) (#136).
      def self.rightmost_ips(req, hops)
        ips = []
        req.env["HTTP_X_FORWARDED_FOR"].to_s.b.split(",").reverse_each do |entry|
          stripped = entry.strip
          next if stripped.empty?

          ip = parse_ip(stripped)
          next if ip.nil?

          ips << ip
          break if ips.length >= hops
        end
        ips
      end

      def self.left_steps(ips, hops, networks)
        steps = 0
        steps += 1 while steps < hops - 1 && steps < ips.length - 1 && trusted_proxy_ip?(ips[steps], networks)
        steps
      end

      def self.parse_ip(value)
        ip = IPAddr.new(value.to_s)
        ip.ipv4_mapped? ? ip.native : ip
      rescue ArgumentError
        nil
      end

      def self.trusted_proxy_networks(cidrs)
        Array(cidrs).filter_map do |cidr|
          next if cidr.to_s.strip.empty?

          begin
            IPAddr.new(cidr.to_s)
          rescue ArgumentError
            nil
          end
        end
      end

      def self.trusted_proxy_ip?(ip, networks)
        networks.any? { |network| network.include?(ip) }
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
        return true if segments.any? { |segment| SCANNER_SEGMENT_PREFIXES.any? { |p| segment.start_with?(p) } }
        return true if segments.include?("config.json")

        segments.any? { |segment| SCANNER_SUFFIXES.any? { |suffix| segment.end_with?(suffix) } }
      end

      def self.safe_warn(logger, **fields)
        logger&.warn(**fields)
      rescue StandardError
        nil
      end

      def self.safe_info(logger, **fields)
        logger&.info(**fields)
      rescue StandardError
        nil
      end

      def self.retry_after_seconds(match_data)
        period = (match_data[:period] || 60).to_i
        return 60 unless period.positive?

        epoch_time = match_data[:epoch_time]
        return period if epoch_time.nil?

        (period - (epoch_time.to_i % period)).clamp(1, period)
      end

      def self.configure!(store: MemoryStore.new, trusted_hops: 1, trusted_proxy_cidrs: [], # rubocop:disable Metrics/ParameterLists
                          scanner_ban_enabled: true, logger: nil, log_left_steps: false)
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

        networks = trusted_proxy_networks(trusted_proxy_cidrs)
        resolver = lambda do |req|
          client_ip_from_networks(req, trusted_hops, networks, logger: log_left_steps ? logger : nil)
        end
        configure_throttles(resolver)
        configure_scanner_ban(resolver, store) if scanner_ban_enabled
        configure_responders(logger)
      end

      def self.configure_throttles(resolver)
        Rack::Attack.throttle("global/ip", limit: 120, period: 60) do |req|
          resolver.call(req) unless static_request?(req)
        end

        Rack::Attack.throttle("static/ip", limit: 300, period: 60) do |req|
          resolver.call(req) if static_request?(req)
        end

        Rack::Attack.throttle("auth/ip", limit: 20, period: 60) do |req|
          next unless normalized_path(req).start_with?("/auth")

          resolver.call(req)
        end

        register_post_throttle("admin_settings/ip", "/settings", limit: 20, resolver: resolver)
        register_post_throttle("admin_ingest/ip", "/newsletters", limit: 30, resolver: resolver)
        register_post_throttle("demo_notices/ip", "/demo/notices", limit: 30, resolver: resolver)
        register_post_throttle("admin_notices/ip", "/notices", limit: 60, resolver: resolver)
        register_post_throttle("admin_routines/ip", "/routines", limit: 60, resolver: resolver)
      end

      def self.configure_scanner_ban(resolver, store)
        # Anchored-window replacement for Rack::Attack::Fail2Ban (#106):
        # Fail2Ban's count key includes the epoch bucket, so probes paced
        # across a minute boundary never accumulate. Here the count is
        # anchored to the first probe (the store preserves a live entry's
        # expiry on increment) with an explicit 60s TTL; the ban key stays
        # Fail2Ban-compatible so `banned?` and pre-existing bans still read.
        Rack::Attack.blocklist("scanner/fail2ban") do |req|
          ip = resolver.call(req)
          discriminator = "scanner:#{ip}"
          next true if Rack::Attack::Fail2Ban.banned?(discriminator)

          if scanner_probe?(req)
            count = store.increment("rack::attack:fail2ban:count:#{discriminator}", 1, expires_in: 60)
            Rack::Attack.cache.write("fail2ban:ban:#{discriminator}", 1, 900) if count.to_i >= 3
            true
          end
        end
      end

      def self.configure_responders(logger)
        Rack::Attack.throttled_responder = lambda do |req|
          match_data = req.env["rack.attack.match_data"] || {}
          safe_warn(
            logger,
            event: "rate_limit_triggered",
            message: "Rate limit triggered",
            matched: req.env["rack.attack.matched"],
            path: normalized_path(req)[0, 256],
            method: req.request_method
          )
          [429, { "content-type" => "text/plain", "retry-after" => retry_after_seconds(match_data).to_s },
           ["Too Many Requests"]]
        end

        Rack::Attack.blocklisted_responder = lambda do |req|
          safe_warn(
            logger,
            event: "scanner_banned",
            message: "Request blocked by scanner fail2ban",
            matched: req.env["rack.attack.matched"],
            path: normalized_path(req)[0, 256],
            method: req.request_method
          )
          [403, { "content-type" => "text/plain" }, ["Forbidden"]]
        end
      end

      def self.register_post_throttle(name, prefix, limit:, resolver:)
        Rack::Attack.throttle(name, limit: limit, period: 60) do |req|
          next unless req.post? && normalized_path(req).start_with?(prefix)

          resolver.call(req)
        end
      end
    end
  end
end
