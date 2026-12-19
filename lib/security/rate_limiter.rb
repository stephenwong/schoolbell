# frozen_string_literal: true

require "rack/attack"
require_relative "headers"

module SchoolBell
  module Security
    class MemoryStore
      MAX_ENTRIES = 10_000

      def initialize
        @data = {}
        @mutex = Mutex.new
      end

      def read(key)
        @mutex.synchronize do
          entry = @data[key]
          return nil unless entry

          if expired?(entry, Time.now.to_f)
            @data.delete(key)
            return nil
          end
          entry[:value]
        end
      end

      def write(key, value, expires_in: nil)
        @mutex.synchronize do
          now = Time.now.to_f
          prune_expired(now)
          enforce_cap(key)
          @data[key] = build_entry(value, now, expires_in)
          true
        end
      end

      def increment(key, amount = 1, expires_in: nil)
        @mutex.synchronize do
          now = Time.now.to_f
          prune_expired(now)
          entry = @data[key]
          if entry.nil?
            enforce_cap(key)
            @data[key] = build_entry(amount, now, expires_in)
            return amount
          end
          entry[:value] += amount
        end
      end

      def delete(key)
        @mutex.synchronize { @data.delete(key) }
      end

      def clear
        @mutex.synchronize { @data.clear }
      end

      private

      def prune_expired(now)
        @data.delete_if { |_, entry| expired?(entry, now) }
      end

      def enforce_cap(key)
        @data.shift while @data.size >= MAX_ENTRIES && !@data.key?(key)
      end

      def expired?(entry, now)
        entry[:expires_at] && now > entry[:expires_at]
      end

      def build_entry(value, now, expires_in)
        { value: value, expires_at: expires_in ? now + expires_in : nil }
      end
    end

    module RateLimiter
      def self.client_ip(req, trusted_hops: 1)
        ips = req.env["HTTP_X_FORWARDED_FOR"].to_s.split(",").map(&:strip).reject(&:empty?)
        return req.ip if ips.empty?

        hops = [trusted_hops.to_i, 1].max
        ips[-hops] || ips.first
      end

      def self.normalized_path(req)
        req.path.to_s.squeeze("/")
      end

      def self.static_path?(path)
        Headers::STATIC_PATH_PREFIXES.any? { |prefix| path.start_with?(prefix) }
      end

      def self.configure!(store: MemoryStore.new, trusted_hops: 1)
        Rack::Attack.cache.store = store
        Rack::Attack.throttles.clear

        Rack::Attack.throttle("global/ip", limit: 120, period: 60) do |req|
          client_ip(req, trusted_hops: trusted_hops) unless static_path?(normalized_path(req))
        end

        Rack::Attack.throttle("auth/ip", limit: 20, period: 60) do |req|
          client_ip(req, trusted_hops: trusted_hops) if normalized_path(req).start_with?("/auth")
        end

        register_post_throttle("admin_ingest/ip", "/newsletters", limit: 30, trusted_hops: trusted_hops)
        register_post_throttle("demo_notices/ip", "/demo/notices", limit: 30, trusted_hops: trusted_hops)
        register_post_throttle("admin_notices/ip", "/notices", limit: 60, trusted_hops: trusted_hops)
      end

      def self.register_post_throttle(name, prefix, limit:, trusted_hops:)
        Rack::Attack.throttle(name, limit: limit, period: 60) do |req|
          client_ip(req, trusted_hops: trusted_hops) if req.post? && normalized_path(req).start_with?(prefix)
        end
      end
    end
  end
end
