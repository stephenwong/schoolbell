# frozen_string_literal: true

require "date"
require "uri"
require_relative "../term_calendar"

module SchoolBell
  module Extraction
    class SanitizationError < StandardError; end

    class Sanitizer
      DATE_REGEX = /\A\d{4}-\d{2}-\d{2}\z/
      TIME_REGEX = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/
      URL_REGEX = %r{(?:https?|ftp):\S+|(?<!\w)//\S+|(?:javascript|vbscript|data|mailto):\s*\S+|\bwww\.\S+}i
      HTML_TAG_REGEX = /<[^>]*>/
      CONTROL_AND_BIDI_REGEX = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u202A-\u202E\u2066-\u2069]/
      REVIEW_THRESHOLD = 0.7

      MAX_EVENTS = 100
      MAX_ROUTINES = 50
      ALLOWED_DAYS = %w[MO TU WE TH FR].freeze

      MAX_TITLE_LENGTH = 200
      MAX_LOCATION_LENGTH = 200
      MAX_ACTION_LENGTH = 500
      MAX_QUOTE_LENGTH = 500
      MAX_SECTION_LENGTH = 100
      MAX_EFFECTIVE_LABEL_LENGTH = 100
      MAX_YEAR_GROUP_LENGTH = 50
      MAX_YEAR_GROUPS = 20

      def initialize(allowed_url_hosts: [])
        @allowed_url_hosts = allowed_url_hosts.map { |h| h.to_s.downcase }.freeze
      end

      def sanitize(raw_payload)
        raise SanitizationError, "Extraction payload must be a Hash" unless raw_payload.is_a?(Hash)

        title = sanitize_text(raw_payload["newsletter_title"], max_len: MAX_TITLE_LENGTH)
        title = "Untitled Newsletter" if title.empty?

        events = Array(raw_payload["events"]).first(MAX_EVENTS).filter_map { |ev| sanitize_event(ev) }
        routines = Array(raw_payload["routines"]).first(MAX_ROUTINES).filter_map do |r|
          sanitize_routine(r, newsletter_title: title)
        end

        {
          "newsletter_title" => title,
          "events" => events,
          "routines" => routines
        }
      end

      private

      def sanitize_event(raw)
        return nil unless raw.is_a?(Hash)

        title = sanitize_text(raw["title"], max_len: MAX_TITLE_LENGTH)
        start_date = valid_date(raw["start_date"])
        return nil if title.empty? || start_date.nil?

        confidence = clamp_confidence(raw["confidence"])

        build_sanitized_event(raw, title, start_date, confidence)
      end

      def build_sanitized_event(raw, title, start_date, confidence)
        end_date = valid_date(raw["end_date"])
        end_date = nil if end_date && end_date < start_date

        {
          "title" => title,
          "start_date" => start_date,
          "end_date" => end_date,
          "start_time" => valid_time(raw["start_time"]),
          "end_time" => valid_time(raw["end_time"]),
          "all_day" => raw["all_day"] == true,
          "year_groups" => sanitize_year_groups(raw["year_groups"]),
          "location" => optional_text(raw["location"], max_len: MAX_LOCATION_LENGTH),
          "action_required" => optional_text(raw["action_required"], max_len: MAX_ACTION_LENGTH),
          "deadline" => valid_date(raw["deadline"]),
          "confidence" => confidence,
          "needs_review" => confidence < REVIEW_THRESHOLD,
          "source_quote" => sanitize_text(raw["source_quote"], max_len: MAX_QUOTE_LENGTH),
          "section_name" => optional_text(raw["section_name"], max_len: MAX_SECTION_LENGTH)
        }
      end

      def sanitize_routine(raw, newsletter_title: nil)
        return nil unless raw.is_a?(Hash)

        title = sanitize_text(raw["title"], max_len: MAX_TITLE_LENGTH)
        days = sanitize_days_of_week(raw["days_of_week"])
        return nil if title.empty? || days.empty?

        effective_label = optional_text(raw["effective_label"], max_len: MAX_EFFECTIVE_LABEL_LENGTH)
        term_info = TermCalendar.resolve_term_dates(
          effective_label: effective_label,
          newsletter_title: newsletter_title
        ) || {}
        start_date, end_date = resolve_routine_dates(raw, term_info)
        confidence = clamp_confidence(raw["confidence"])

        {
          "title" => title,
          "year_groups" => sanitize_year_groups(raw["year_groups"]),
          "days_of_week" => days,
          "effective_label" => effective_label || term_info[:effective_label],
          "start_date" => start_date,
          "end_date" => end_date,
          "source_quote" => sanitize_text(raw["source_quote"], max_len: MAX_QUOTE_LENGTH),
          "section_name" => optional_text(raw["section_name"], max_len: MAX_SECTION_LENGTH),
          "confidence" => confidence,
          "needs_review" => confidence < REVIEW_THRESHOLD
        }
      end

      def resolve_routine_dates(raw, term_info)
        raw_start = valid_date(raw["start_date"])
        raw_end = valid_date(raw["end_date"])
        start_date = raw_start || term_info[:start_date]
        end_date = raw_end.nil? && raw["end_date"].to_s.strip.empty? ? term_info[:end_date] : raw_end
        end_date = nil if start_date && end_date && end_date < start_date
        [start_date, end_date]
      end

      def sanitize_days_of_week(raw_days)
        Array(raw_days)
          .map { |d| d.to_s.strip.upcase }
          .select { |d| ALLOWED_DAYS.include?(d) }
          .uniq
      end

      def sanitize_year_groups(raw_groups)
        Array(raw_groups)
          .first(MAX_YEAR_GROUPS)
          .map { |yg| sanitize_text(yg, max_len: MAX_YEAR_GROUP_LENGTH) }
          .reject(&:empty?)
      end

      def optional_text(value, max_len:)
        cleaned = sanitize_text(value, max_len: max_len)
        cleaned.empty? ? nil : cleaned
      end

      def sanitize_text(value, max_len:)
        text = value.to_s.gsub(CONTROL_AND_BIDI_REGEX, "").gsub(HTML_TAG_REGEX, "").gsub(/[<>]/, "")
        text = strip_unallowlisted_urls(text)
        text.gsub(/\s+/, " ").strip.slice(0, max_len)
      end

      def strip_unallowlisted_urls(text)
        text.gsub(URL_REGEX) do |match|
          allowlisted_url?(match) ? match : ""
        end
      end

      def allowlisted_url?(url_str)
        return false if @allowed_url_hosts.empty?

        uri = URI.parse(url_str)
        uri.is_a?(URI::HTTPS) && @allowed_url_hosts.include?(uri.host&.downcase)
      rescue URI::InvalidURIError
        false
      end

      def valid_date(value)
        str = value.to_s.strip
        return nil unless DATE_REGEX.match?(str)

        Date.iso8601(str).iso8601
      rescue Date::Error
        nil
      end

      def valid_time(value)
        str = value.to_s.strip
        TIME_REGEX.match?(str) ? str : nil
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
