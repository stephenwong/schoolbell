# frozen_string_literal: true

require "ipaddr"
require_relative "safe_log"

module SchoolBell
  module Security
    module ClientIp
      def self.client_ip(req, trusted_hops: 1, trusted_proxy_cidrs: [], logger: nil)
        client_ip_from_networks(req, trusted_hops, trusted_proxy_networks(trusted_proxy_cidrs), logger: logger)
      end

      def self.client_ip_from_networks(req, trusted_hops, networks, logger: nil)
        hops = [trusted_hops.to_i, 1].max
        ips = rightmost_ips(req, hops)
        return client_key(parse_ip(req.ip)) || req.ip if ips.empty?

        steps = left_steps(ips, hops, networks)
        if steps.positive?
          SafeLog.info(
            logger,
            event: "client_ip_left_step",
            message: "Trusted proxy left-step applied to client IP",
            rightmost_ip: ips.first.to_s,
            resolved_ip: client_key(ips[steps])
          )
        end
        client_key(ips[steps])
      end

      # One home connection has a whole IPv6 /64, and can use a new address in it
      # for every request, so all of them count as one client.
      def self.client_key(address)
        return if address.nil?

        (address.ipv6? ? address.mask(64) : address).to_s
      end

      def self.rightmost_ips(req, hops)
        rightmost_ips_from_xff(req.env["HTTP_X_FORWARDED_FOR"], hops)
      end

      # Reverse-iterate stopping once enough parseable entries are found
      # (rightmost first): only the rightmost `hops` entries can influence
      # the result, so a crafted XFF with thousands of entries costs O(hops)
      # parses instead of O(entries) (#136).
      def self.rightmost_ips_from_xff(value, hops)
        ips = []
        value.to_s.b.split(",").reverse_each do |entry|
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
    end
  end
end
