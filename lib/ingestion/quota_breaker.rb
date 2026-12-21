# frozen_string_literal: true

require "tzinfo"

module SchoolBell
  module Ingestion
    class QuotaError < StandardError; end
    class QuotaExceededError < QuotaError; end

    class QuotaBreaker
      TTL_SECONDS = 90 * 86_400

      def initialize(firestore:, max_daily_calls:, prefix: "", clock: -> { Time.now.utc }, timezone: nil)
        @firestore = firestore
        @max_daily_calls = Integer(max_daily_calls)
        @prefix = prefix.to_s
        @clock = clock
        @timezone = timezone
      end

      def consume!
        now = @clock.call.utc
        date_key = local_date_key(now)
        doc_ref = @firestore.doc("#{@prefix}usage_counters/#{date_key}")

        @firestore.transaction do |tx|
          snapshot = tx.get(doc_ref)
          current_calls = snapshot.exists? ? (snapshot[:gemini_calls] || 0).to_i : 0

          if current_calls >= @max_daily_calls
            raise QuotaExceededError, "Daily Gemini quota exceeded (#{current_calls}/#{@max_daily_calls})"
          end

          next_calls = current_calls + 1
          tx.set(doc_ref, counter_payload(next_calls, date_key, now), merge: true)
          next_calls
        end
      rescue QuotaExceededError
        raise
      rescue StandardError => e
        raise QuotaError, "Firestore quota check failed: #{e.class}"
      end

      private

      def local_date_key(now)
        return now.strftime("%Y-%m-%d") if @timezone.to_s.strip.empty?

        TZInfo::Timezone.get(@timezone).to_local(now).strftime("%Y-%m-%d")
      end

      def counter_payload(next_calls, date_key, now)
        {
          gemini_calls: next_calls,
          date: date_key,
          expires_at: now + TTL_SECONDS,
          updated_at: now
        }
      end
    end
  end
end
