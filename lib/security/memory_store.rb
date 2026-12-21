# frozen_string_literal: true

module SchoolBell
  module Security
    class MemoryStore
      MAX_ENTRIES = 10_000
      PRUNE_INTERVAL = 10.0

      def initialize
        @data = {}
        @mutex = Mutex.new
        @last_prune_at = Time.now.to_f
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
          maybe_prune_expired(now)
          enforce_cap(key)
          @data[key] = build_entry(value, now, expires_in)
          true
        end
      end

      def increment(key, amount = 1, expires_in: nil)
        @mutex.synchronize do
          now = Time.now.to_f
          maybe_prune_expired(now)
          entry = @data[key]
          if entry.nil? || expired?(entry, now)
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

      def maybe_prune_expired(now)
        return unless (now - @last_prune_at) >= PRUNE_INTERVAL

        @data.delete_if { |_, entry| expired?(entry, now) }
        @last_prune_at = now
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
  end
end
