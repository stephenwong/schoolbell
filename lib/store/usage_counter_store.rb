# frozen_string_literal: true

require_relative "collection_helpers"

module SchoolBell
  module Store
    class UsageCounterStore
      include CollectionHelpers

      class LimitExceededError < StandardError
        attr_reader :current_calls, :max_calls

        def initialize(current_calls, max_calls)
          @current_calls = current_calls
          @max_calls = max_calls
          super("usage counter at limit (#{current_calls}/#{max_calls})")
        end
      end

      COLLECTION = "usage_counters"
      TTL_DAYS = 90
      TTL_SECONDS = TTL_DAYS * CollectionHelpers::SECONDS_PER_DAY

      def self.document_path(prefix, date_key)
        "#{prefix}#{COLLECTION}/#{date_key}"
      end

      def self.counter_payload(gemini_calls, date_key, now)
        {
          gemini_calls: gemini_calls,
          date: date_key.to_s,
          expires_at: now + TTL_SECONDS,
          updated_at: now
        }
      end

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def increment_bounded!(date_key, max_calls:, now:)
        key = date_key.to_s
        doc_ref = col(COLLECTION).doc(key)
        @client.transaction do |tx|
          snapshot = tx.get(doc_ref)
          data = snapshot.exists? ? symbolize_keys(snapshot.data) : {}
          current_calls = (data[:gemini_calls] || 0).to_i
          raise LimitExceededError.new(current_calls, max_calls) if current_calls >= max_calls

          next_calls = current_calls + 1
          tx.set(doc_ref, self.class.counter_payload(next_calls, key, now), merge: true)
          next_calls
        end
      end
    end
  end
end
