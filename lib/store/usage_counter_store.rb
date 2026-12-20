# frozen_string_literal: true

require_relative "collection_helpers"

module SchoolBell
  module Store
    class UsageCounterStore
      include CollectionHelpers

      TTL_DAYS = 90
      SECONDS_PER_DAY = CollectionHelpers::SECONDS_PER_DAY

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def get(date_key)
        fetch_record("usage_counters", date_key) { |id, data| normalize(id, data) }
      end

      def touch(date_key, gemini_calls:, now: Time.now.utc)
        expires_at = now + (TTL_DAYS * SECONDS_PER_DAY)
        payload = {
          date: date_key.to_s,
          gemini_calls: Integer(gemini_calls),
          expires_at: expires_at,
          updated_at: now
        }
        col("usage_counters").doc(date_key.to_s).set(payload, merge: true)
        normalize(date_key.to_s, payload)
      end

      def normalize(id, raw)
        data = symbolize_keys(raw)
        {
          date: id,
          gemini_calls: data.fetch(:gemini_calls, 0),
          expires_at: data[:expires_at],
          updated_at: data[:updated_at]
        }
      end
    end
  end
end
