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

          if entry[:expires_at] && Time.now.to_f > entry[:expires_at]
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
          expires_at = expires_in ? now + expires_in : nil
          @data[key] = { value: value, expires_at: expires_at }
          true
        end
      end

      def increment(key, amount = 1, expires_in: nil)
        @mutex.synchronize do
          now = Time.now.to_f
          prune_expired(now)
          entry = @data[key]
          if entry.nil?
            expires_at = expires_in ? now + expires_in : nil
            @data[key] = { value: amount, expires_at: expires_at }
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
        @data.delete_if { |_, entry| entry[:expires_at] && now > entry[:expires_at] }
      end
    end

    module RateLimiter
      def self.client_ip(req)
        forwarded = req.env["HTTP_X_FORWARDED_FOR"]
        if forwarded && !forwarded.strip.empty?
          last_ip = forwarded.split(",").map(&:strip).reject(&:empty?).last
          return last_ip if last_ip
        end

        req.ip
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
