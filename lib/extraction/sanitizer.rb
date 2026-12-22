# frozen_string_literal: true

require "date"
require "uri"
require_relative "../term_calendar"
require_relative "../validation_constants"
require_relative "../text_scrub"
require_relative "sanitizer/text_cleaning"
require_relative "sanitizer/year_drift"
require_relative "sanitizer/items"

module SchoolBell
  module Extraction
    class SanitizationError < StandardError; end

    class Sanitizer
      include SanitizerTextCleaning
      include SanitizerYearDrift
      include SanitizerItems

      DATE_REGEX = ValidationConstants::ISO_DATE_REGEX
      TIME_REGEX = ValidationConstants::TIME_REGEX
      URL_REGEX = ValidationConstants::URL_PATTERN
      HTML_TAG_REGEX = TextScrub::HTML_TAG_REGEX
      CONTROL_AND_BIDI_REGEX = TextScrub::CONTROL_AND_BIDI_REGEX
      REVIEW_THRESHOLD = ValidationConstants::REVIEW_THRESHOLD

      MAX_EVENTS = 100
      MAX_ROUTINES = 50
      ALLOWED_DAYS = ValidationConstants::WEEKDAYS

      MAX_TITLE_LENGTH = ValidationConstants::MAX_TITLE_LENGTH
      MAX_LOCATION_LENGTH = ValidationConstants::MAX_LOCATION_LENGTH
      MAX_ACTION_LENGTH = 500
      MAX_QUOTE_LENGTH = 500
      MAX_SECTION_LENGTH = 100
      MAX_EFFECTIVE_LABEL_LENGTH = ValidationConstants::MAX_EXTRACTED_EFFECTIVE_LABEL_LENGTH
      MAX_YEAR_GROUP_LENGTH = ValidationConstants::MAX_YEAR_GROUP_LENGTH
      MAX_YEAR_GROUPS = ValidationConstants::MAX_YEAR_GROUPS

      WEEKDAY_MAP = {
        "sunday" => 0, "sun" => 0,
        "monday" => 1, "mon" => 1,
        "tuesday" => 2, "tues" => 2, "tue" => 2,
        "wednesday" => 3, "wed" => 3,
        "thursday" => 4, "thurs" => 4, "thur" => 4, "thu" => 4,
        "friday" => 5, "fri" => 5,
        "saturday" => 6, "sat" => 6
      }.freeze
      WEEKDAY_REGEX = /\b(#{WEEKDAY_MAP.keys.join("|")})\b/i
      MONTH_PATTERN = "january|february|march|april|may|june|july|august|september|october|november|december|" \
                      "jan|feb|mar|apr|jun|jul|aug|sep|sept|oct|nov|dec"
      DATE_MENTION_REGEX = %r{\b(?:#{MONTH_PATTERN})\b|\b\d{1,2}[/-]\d{1,2}(?:[/-]\d{2,4})?\b}i
      EVIDENCE_PROXIMITY_CHARS = 25

      def initialize(allowed_url_hosts: [])
        @allowed_url_hosts = allowed_url_hosts.map { |h| h.to_s.downcase }.freeze
      end

      def sanitize(raw_payload)
        raise SanitizationError, "Extraction payload must be a Hash" unless raw_payload.is_a?(Hash)

        raw_payload = scrub_strings(raw_payload)
        title = sanitize_text_unscrubbed(raw_payload["newsletter_title"], max_len: MAX_TITLE_LENGTH)
        title = "Untitled Newsletter" if title.empty?
        anchor_year = TermCalendar.extract_year(title) || Date.today.year

        events = Array(raw_payload["events"]).first(MAX_EVENTS).filter_map do |ev|
          sanitize_event(ev, anchor_year: anchor_year)
        end
        routines = Array(raw_payload["routines"]).first(MAX_ROUTINES).filter_map do |r|
          sanitize_routine(r, newsletter_title: title, anchor_year: anchor_year)
        end

        {
          "newsletter_title" => title,
          "newsletter_date" => sanitize_newsletter_date(raw_payload["newsletter_date"]),
          "events" => events,
          "routines" => routines
        }
      end

      def self.scrub_string(value)
        TextScrub.scrub_string(value)
      end

      def self.strip_html_tags(text)
        TextScrub.strip_html_tags(text)
      end

      private

      def scrub_strings(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, item), acc|
            acc[self.class.scrub_string(key)] = scrub_strings(item)
          end
        when Array
          value.map { |item| scrub_strings(item) }
        when String
          self.class.scrub_string(value)
        else
          value
        end
      end

      # Inputs on the #sanitize path have already passed scrub_strings at
      # the boundary; value.to_s handles non-String leaves untouched there.
      def valid_date_unscrubbed(value)
        ValidationConstants.normalize_iso_date(value.to_s.strip)
      end

      # Publication date is identity metadata only: strict ISO and within
      # +/-12 months of the scan date (anchored to Date.today, never the
      # title-derived anchor_year), otherwise nil so callers fall back.
      def sanitize_newsletter_date(value)
        iso = valid_date_unscrubbed(value)
        return nil unless iso

        date = Date.iso8601(iso)
        date.iso8601 if date.between?(Date.today << 12, Date.today >> 12)
      rescue Date::Error
        nil
      end

      def valid_time_unscrubbed(value)
        ValidationConstants.normalize_time(value.to_s.strip)
      end

      def clamp_confidence(value)
        num = Float(value)
        return 0.0 unless num.finite?

        num.clamp(0.0, 1.0)
      rescue ArgumentError, TypeError
        0.0
      end
    end
  end
end
