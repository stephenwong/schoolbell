# frozen_string_literal: true

require "ipaddr"
require "rack/attack"
require_relative "memory_store"
require_relative "static_assets"

module SchoolBell
  module Security
    module RateLimiter # rubocop:disable Metrics/ModuleLength
      SCANNER_PREFIXES = %w[
        /.env /.git /wp-admin /wp-login.php /phpmyadmin /phpinfo /xmlrpc.php /actuator /cgi-bin
      ].freeze
      SCANNER_SUFFIXES = %w[.php .asp .aspx .jsp .sql .bak].freeze

      def self.client_ip(req, trusted_hops: 1, trusted_proxy_cidrs: [])
        raw_entries = req.env["HTTP_X_FORWARDED_FOR"].to_s.split(",").map(&:strip).reject(&:empty?)
        ips = raw_entries.filter_map { |entry| parse_ip(entry) }
        return req.ip if ips.empty?

        hops = [trusted_hops.to_i, 1].max
        networks = trusted_proxy_networks(trusted_proxy_cidrs)
        index = ips.length - 1
        steps = 0
        while steps < hops - 1 && index.positive? && trusted_proxy_ip?(ips[index], networks)
          index -= 1
          steps += 1
        end
        ips[index].to_s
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
        return true if SCANNER_PREFIXES.any? { |prefix| path.start_with?(prefix) }

        SCANNER_SUFFIXES.any? { |suffix| path.end_with?(suffix) }
      end

      def self.configure!(store: MemoryStore.new, trusted_hops: 1, trusted_proxy_cidrs: [],
                          scanner_ban_enabled: true, logger: nil)
        Rack::Attack.cache.store = store
        Rack::Attack.throttles.clear
        Rack::Attack.blocklists.clear

        configure_throttles(trusted_hops, trusted_proxy_cidrs)
        configure_scanner_ban(trusted_hops, trusted_proxy_cidrs) if scanner_ban_enabled
        configure_responders(logger)
      end

      def self.configure_throttles(trusted_hops, trusted_proxy_cidrs)
        Rack::Attack.throttle("global/ip", limit: 120, period: 60) do |req|
          unless static_request?(req)
            client_ip(req, trusted_hops: trusted_hops, trusted_proxy_cidrs: trusted_proxy_cidrs)
          end
        end

        Rack::Attack.throttle("static/ip", limit: 300, period: 60) do |req|
          client_ip(req, trusted_hops: trusted_hops, trusted_proxy_cidrs: trusted_proxy_cidrs) if static_request?(req)
        end

        Rack::Attack.throttle("auth/ip", limit: 20, period: 60) do |req|
          next unless normalized_path(req).start_with?("/auth")

          client_ip(req, trusted_hops: trusted_hops, trusted_proxy_cidrs: trusted_proxy_cidrs)
        end

        register_post_throttle("admin_settings/ip", "/settings", limit: 20,
                                                                 trusted_hops: trusted_hops,
                                                                 trusted_proxy_cidrs: trusted_proxy_cidrs)
        register_post_throttle("admin_ingest/ip", "/newsletters", limit: 30,
                                                                  trusted_hops: trusted_hops,
                                                                  trusted_proxy_cidrs: trusted_proxy_cidrs)
        register_post_throttle("demo_notices/ip", "/demo/notices", limit: 30,
                                                                   trusted_hops: trusted_hops,
                                                                   trusted_proxy_cidrs: trusted_proxy_cidrs)
        register_post_throttle("admin_notices/ip", "/notices", limit: 60,
                                                               trusted_hops: trusted_hops,
                                                               trusted_proxy_cidrs: trusted_proxy_cidrs)
      end

      def self.configure_scanner_ban(trusted_hops, trusted_proxy_cidrs)
        Rack::Attack.blocklist("scanner/fail2ban") do |req|
          ip = client_ip(req, trusted_hops: trusted_hops, trusted_proxy_cidrs: trusted_proxy_cidrs)
          Rack::Attack::Fail2Ban.filter("scanner:#{ip}", maxretry: 3, findtime: 60, bantime: 900) do
            scanner_probe?(req)
          end
        end
      end

      def self.configure_responders(logger)
        Rack::Attack.throttled_responder = lambda do |req|
          match_data = req.env["rack.attack.match_data"] || {}
          retry_after = (match_data[:period] || 60).to_i
          logger&.warn(
            event: "rate_limit_triggered",
            message: "Rate limit triggered",
            matched: req.env["rack.attack.matched"],
            path: normalized_path(req)[0, 256],
            method: req.request_method
          )
          [429, { "content-type" => "text/plain", "retry-after" => retry_after.to_s }, ["Too Many Requests"]]
        end

        Rack::Attack.blocklisted_responder = lambda do |req|
          logger&.warn(
            event: "scanner_banned",
            message: "Request blocked by scanner fail2ban",
            matched: req.env["rack.attack.matched"],
            path: normalized_path(req)[0, 256],
            method: req.request_method
          )
          [403, { "content-type" => "text/plain" }, ["Forbidden"]]
        end
      end

      def self.register_post_throttle(name, prefix, limit:, trusted_hops:, trusted_proxy_cidrs:)
        Rack::Attack.throttle(name, limit: limit, period: 60) do |req|
          next unless req.post? && normalized_path(req).start_with?(prefix)

          client_ip(req, trusted_hops: trusted_hops, trusted_proxy_cidrs: trusted_proxy_cidrs)
        end
      end
    end
  end
end
