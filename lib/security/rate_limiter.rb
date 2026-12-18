# frozen_string_literal: true

require "rack/attack"

module SchoolBell
  module Security
    class MemoryStore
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
          client_ip(req) if req.post? && req.path.start_with?("/admin/sources")
        end
      end
    end
  end
end
