# frozen_string_literal: true

require "tzinfo"
require_relative "../errors/quota_errors"
require_relative "../store/usage_counter_store"

module SchoolBell
  module Ingestion
    class QuotaBreaker
      LIMIT_ERROR = Store::UsageCounterStore::LimitExceededError

      def initialize(usage_counter_store:, max_daily_calls:, clock: -> { Time.now.utc }, timezone: nil, logger: nil)
        @usage_counter_store = usage_counter_store
        @max_daily_calls = Integer(max_daily_calls)
        @clock = clock
        @timezone = timezone
        @logger = logger
      end

      def consume!
        now = @clock.call.utc
        date_key = local_date_key(now)
        @usage_counter_store.increment_bounded!(date_key, max_calls: @max_daily_calls, now: now)
      rescue LIMIT_ERROR => e
        @logger&.warn(event: "quota_exceeded", message: "Daily Gemini call limit reached",
                      current_calls: e.current_calls, max_calls: e.max_calls)
        raise QuotaExceededError, "Daily Gemini quota exceeded (#{e.current_calls}/#{e.max_calls})"
      rescue StandardError => e
        raise QuotaError, "Quota check failed: #{e.class}"
      end

      private

      def local_date_key(now)
        return now.strftime("%Y-%m-%d") if @timezone.to_s.strip.empty?

        TZInfo::Timezone.get(@timezone).to_local(now).strftime("%Y-%m-%d")
      end
    end
  end
end
