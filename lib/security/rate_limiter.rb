# frozen_string_literal: true

require "rack/attack"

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
      def self.client_ip(req)
        last_ip = req.env["HTTP_X_FORWARDED_FOR"].to_s.split(",").map(&:strip).reject(&:empty?).last
        last_ip || req.ip
      end

      def self.configure!(store: MemoryStore.new)
        Rack::Attack.cache.store = store
        Rack::Attack.throttles.clear

        Rack::Attack.throttle("auth/ip", limit: 20, period: 60) do |req|
          client_ip(req) if req.path.start_with?("/auth")
        end

        Rack::Attack.throttle("admin_ingest/ip", limit: 30, period: 60) do |req|
          client_ip(req) if req.post? && req.path.start_with?("/newsletters")
        end

        Rack::Attack.throttle("demo_notices/ip", limit: 60, period: 60) do |req|
          client_ip(req) if req.post? && req.path.start_with?("/demo/notices")
        end

        Rack::Attack.throttle("admin_notices/ip", limit: 60, period: 60) do |req|
          client_ip(req) if req.post? && req.path.start_with?("/notices")
        end
      end
    end
  end
end
