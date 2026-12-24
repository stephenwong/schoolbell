# frozen_string_literal: true

require "date"

module SchoolBell
  module Store
    module Retention
      SECONDS_PER_DAY = 86_400
      DATE_ANCHORED_TTL_DAYS = 180
      MIN_TTL_DAYS = 30
      WEEK_SECONDS = 7 * SECONDS_PER_DAY
      # Firestore refuses a later time.
      LATEST_EXPIRY = Time.utc(9999, 12, 31)

      module_function

      def compute_expires_at(date_str, now, calendar_linked: false)
        date_str = date_str.to_s.strip
        if date_str.empty?
          return nil if calendar_linked

          return now + (DATE_ANCHORED_TTL_DAYS * SECONDS_PER_DAY)
        end

        parsed = Date.iso8601(date_str)
        anchor = Time.utc(parsed.year, parsed.month, parsed.day) + (DATE_ANCHORED_TTL_DAYS * SECONDS_PER_DAY)
        floor = now + (MIN_TTL_DAYS * SECONDS_PER_DAY)
        anchor.clamp(floor, LATEST_EXPIRY)
      rescue Date::Error, TypeError
        calendar_linked ? nil : now + (DATE_ANCHORED_TTL_DAYS * SECONDS_PER_DAY)
      end
    end
  end
end
