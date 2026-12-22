# frozen_string_literal: true

require "date"
require "uri"
require_relative "../term_calendar"
require_relative "../validation_constants"

module SchoolBell
  module Extraction
    class SanitizationError < StandardError; end

    class Sanitizer # rubocop:disable Metrics/ClassLength
      DATE_REGEX = ValidationConstants::ISO_DATE_REGEX
      TIME_REGEX = ValidationConstants::TIME_REGEX
      URL_REGEX = ValidationConstants::URL_PATTERN
      HTML_TAG_REGEX = /<[^>]*>/
      CONTROL_AND_BIDI_REGEX = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u202A-\u202E\u2066-\u2069]/
      REVIEW_THRESHOLD = 0.7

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
        title = sanitize_text(raw_payload["newsletter_title"], max_len: MAX_TITLE_LENGTH)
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
        text = value.to_s
        text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
        text.valid_encoding? ? text : text.scrub("")
      end

      def self.strip_html_tags(text)
        cleaned = scrub_string(text)
        cleaned = cleaned.gsub(HTML_TAG_REGEX, "") while HTML_TAG_REGEX.match?(cleaned)
        cleaned.gsub(/[<>]/, "")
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

      def sanitize_event(raw, anchor_year:)
        return nil unless raw.is_a?(Hash)

        title = sanitize_text(raw["title"], max_len: MAX_TITLE_LENGTH)
        start_date = valid_date(raw["start_date"])
        return nil if title.empty? || start_date.nil?

        confidence = clamp_confidence(raw["confidence"])

        build_sanitized_event(raw, title, start_date, confidence, anchor_year: anchor_year)
      end

      def build_sanitized_event(raw, title, start_date, confidence, anchor_year:)
        source_quote = sanitize_text(raw["source_quote"], max_len: MAX_QUOTE_LENGTH)
        corrected_start, end_date, deadline, year_needs_review = correct_year_drift_and_dates(
          start_date, valid_date(raw["end_date"]),
          anchor_year: anchor_year, source_quote: source_quote, deadline: valid_date(raw["deadline"])
        )
        deadline, deadline_needs_review = gate_event_deadline(deadline, end_date || corrected_start)
        far_future_review = far_future_date?(corrected_start, end_date, deadline, anchor_year)
        start_time, end_time = sanitize_event_times(raw, corrected_start, end_date)

        {
          "title" => title,
          "start_date" => corrected_start,
          "end_date" => end_date,
          "start_time" => start_time,
          "end_time" => end_time,
          "all_day" => raw["all_day"] == true,
          "year_groups" => sanitize_year_groups(raw["year_groups"]),
          "location" => optional_text(raw["location"], max_len: MAX_LOCATION_LENGTH),
          "action_required" => optional_text(raw["action_required"], max_len: MAX_ACTION_LENGTH),
          "deadline" => deadline,
          "confidence" => confidence,
          "needs_review" => confidence < REVIEW_THRESHOLD || year_needs_review || deadline_needs_review ||
            far_future_review,
          "source_quote" => source_quote,
          "section_name" => optional_text(raw["section_name"], max_len: MAX_SECTION_LENGTH)
        }
      end

      def gate_event_deadline(deadline, event_end)
        return [deadline, false] if deadline.nil? || deadline <= event_end

        [nil, true]
      end

      def far_future_date?(*dates, anchor_year)
        dates.compact.any? { |date_str| Date.iso8601(date_str).year > anchor_year + 2 }
      end

      def sanitize_event_times(raw, start_date, end_date)
        start_time = valid_time(raw["start_time"])
        end_time = valid_time(raw["end_time"])
        same_day = end_date.nil? || end_date == start_date
        end_time = ValidationConstants.clamp_end_time(start_time, end_time, same_day: same_day)
        [start_time, end_time]
      end

      def correct_drifted_year(date_str, anchor_year:, source_quote:)
        date = Date.iso8601(date_str)
        return [date_str, false, date.year] if date.year >= anchor_year

        quote = source_quote.to_s
        return [date_str, !year_in_date_phrase?(quote, date.year), date.year] if quote.match?(/\b#{date.year}\b/)

        candidate = shift_date_year(date, anchor_year)
        weekday_match = scoped_weekday_match(quote)
        return resolve_weekday_drift(date, date_str, anchor_year, candidate, weekday_match) if weekday_match

        unscoped_weekday = quote.match?(WEEKDAY_REGEX)
        candidate ? [candidate.iso8601, unscoped_weekday, anchor_year] : [date_str, true, date.year]
      end

      def scoped_weekday_match(text)
        each_regex_match(text, WEEKDAY_REGEX) do |match|
          return match[0] if near_date_mention?(text, match)
        end
        nil
      end

      def year_in_date_phrase?(text, year)
        return true if text.match?(/\b#{year}-\d{2}-\d{2}\b/)

        year_match = text.match(/\b#{year}\b/)
        !year_match.nil? && near_date_mention?(text, year_match)
      end

      def near_date_mention?(text, match)
        sentence_start, sentence_end = sentence_range(text, match.begin(0))
        each_regex_match(text, DATE_MENTION_REGEX) do |mention|
          next unless mention.begin(0) >= sentence_start && mention.begin(0) < sentence_end

          return true if mention_gap(match, mention) <= EVIDENCE_PROXIMITY_CHARS
        end
        false
      end

      def mention_gap(first_match, second_match)
        return second_match.begin(0) - first_match.end(0) if first_match.end(0) <= second_match.begin(0)
        return first_match.begin(0) - second_match.end(0) if second_match.end(0) <= first_match.begin(0)

        0
      end

      def sentence_range(text, index)
        prefix = text[0...index]
        sentence_start = (prefix.rindex(/[.!?]/) || -1) + 1
        terminator = (text[index..] || "").index(/[.!?]/)
        [sentence_start, terminator ? index + terminator : text.length]
      end

      def each_regex_match(text, regex)
        pos = 0
        while (match = regex.match(text, pos))
          yield match
          pos = match.end(0) > match.begin(0) ? match.end(0) : match.end(0) + 1
        end
      end

      def resolve_weekday_drift(date, date_str, anchor_year, candidate, weekday_match)
        expected_wday = WEEKDAY_MAP[weekday_match.downcase]
        return [candidate.iso8601, false, anchor_year] if candidate&.wday == expected_wday

        next_year = anchor_year + 1
        next_candidate = shift_date_year(date, next_year)
        return [next_candidate.iso8601, false, next_year] if next_candidate&.wday == expected_wday

        candidate ? [candidate.iso8601, true, anchor_year] : [date_str, true, date.year]
      end

      def shift_same_drifted_year(date_str, from_year:, to_year:)
        return date_str if date_str.nil?

        date = Date.iso8601(date_str)
        return date_str unless date.year == from_year

        shift_date_year(date, to_year)&.iso8601 || date_str
      end

      def shift_date_year(date, target_year)
        Date.new(target_year, date.month, date.day)
      rescue Date::Error
        nil
      end

      def sanitize_routine(raw, newsletter_title:, anchor_year:)
        return nil unless raw.is_a?(Hash)

        title = sanitize_text(raw["title"], max_len: MAX_TITLE_LENGTH)
        days = sanitize_days_of_week(raw["days_of_week"])
        return nil if title.empty? || days.empty?

        effective_label = optional_text(raw["effective_label"], max_len: MAX_EFFECTIVE_LABEL_LENGTH)
        term_info = TermCalendar.resolve_term_dates(
          effective_label: effective_label,
          newsletter_title: newsletter_title
        ) || {}
        source_quote = sanitize_text(raw["source_quote"], max_len: MAX_QUOTE_LENGTH)
        start_date, end_date = resolve_routine_dates(raw, term_info)
        start_date, end_date, _, year_needs_review = correct_year_drift_and_dates(
          start_date, end_date, anchor_year: anchor_year, source_quote: source_quote
        )
        start_date, end_date, routine_end_review = guard_routine_end_date(start_date, end_date, days)
        confidence = clamp_confidence(raw["confidence"])

        {
          "title" => title,
          "year_groups" => sanitize_year_groups(raw["year_groups"]),
          "days_of_week" => days,
          "effective_label" => effective_label || term_info[:effective_label],
          "start_date" => start_date,
          "end_date" => end_date,
          "source_quote" => source_quote,
          "section_name" => optional_text(raw["section_name"], max_len: MAX_SECTION_LENGTH),
          "confidence" => confidence,
          "needs_review" => confidence < REVIEW_THRESHOLD || year_needs_review || routine_end_review
        }
      end

      # Producer defense-in-depth for #4/#5: nil the end (and flag) when the
      # snapped first occurrence would fall after it. A nil start means the
      # builder defaults to today, so snap from Date.today here; the builder
      # backstop covers legacy/manual/today-drift paths.
      def guard_routine_end_date(start_date, end_date, days)
        return [start_date, end_date, false] if end_date.nil?

        effective_start = start_date ? Date.iso8601(start_date) : Date.today
        return [start_date, nil, true] if snap_to_weekday(effective_start, days) > Date.iso8601(end_date)

        [start_date, end_date, false]
      end

      def snap_to_weekday(date, days)
        target_wdays = days.map { |day| ValidationConstants::WEEKDAY_TO_WDAY.fetch(day) }
        snapped = date
        snapped += 1 until target_wdays.include?(snapped.wday)
        snapped
      end

      def correct_year_drift_and_dates(start_date, end_date, anchor_year:, source_quote:, deadline: nil)
        return [start_date, end_date, deadline, false] if start_date.nil?

        orig_year = Date.iso8601(start_date).year
        corrected_start, year_needs_review, target_year = correct_drifted_year(
          start_date, anchor_year: anchor_year, source_quote: source_quote
        )
        if target_year != orig_year
          original_end = end_date
          end_date = shift_same_drifted_year(end_date, from_year: orig_year, to_year: target_year)
          deadline = shift_same_drifted_year(deadline, from_year: orig_year, to_year: target_year)
          end_date, end_needs_review = delta_shift_end_date(
            original_end, end_date, Date.iso8601(start_date), corrected_start, target_year - orig_year
          )
          year_needs_review ||= end_needs_review
        end
        end_date = ValidationConstants.clamp_end_date(corrected_start, end_date)
        [corrected_start, end_date, deadline, year_needs_review]
      end

      # Only when the original end was valid (>= original start) but the
      # same-year shift leaves it before the corrected start, shift it by the
      # same year delta so duration is preserved (#6). Ends already at/after
      # the corrected start are never shifted. A failed shift (Feb 29 into a
      # non-leap year) flags review and leaves the end to be clamped away.
      def delta_shift_end_date(original_end, shifted_end, original_start, corrected_start, delta)
        return [shifted_end, false] if original_end.nil? || shifted_end.nil?

        original_end_date = Date.iso8601(original_end)
        return [shifted_end, false] unless original_end_date >= original_start
        return [shifted_end, false] if Date.iso8601(shifted_end) >= Date.iso8601(corrected_start)

        shifted = shift_date_year(original_end_date, original_end_date.year + delta)
        shifted ? [shifted.iso8601, false] : [shifted_end, true]
      end

      def resolve_routine_dates(raw, term_info)
        raw_start = valid_date(raw["start_date"])
        raw_end = valid_date(raw["end_date"])
        start_date = raw_start || term_info[:start_date]
        end_date = ValidationConstants.clamp_end_date(start_date, raw_end || term_info[:end_date])
        [start_date, end_date]
      end

      def sanitize_days_of_week(raw_days)
        Array(raw_days).map { |d| self.class.scrub_string(d).strip.upcase }
                       .select { |d| ALLOWED_DAYS.include?(d) }.uniq
      end

      def sanitize_year_groups(raw_groups)
        Array(raw_groups).first(MAX_YEAR_GROUPS)
                         .map { |yg| sanitize_text(yg, max_len: MAX_YEAR_GROUP_LENGTH) }.reject(&:empty?)
      end

      def optional_text(value, max_len:)
        cleaned = sanitize_text(value, max_len: max_len)
        cleaned.empty? ? nil : cleaned
      end

      def sanitize_text(value, max_len:)
        text = self.class.strip_html_tags(self.class.scrub_string(value).gsub(CONTROL_AND_BIDI_REGEX, ""))
        strip_unallowlisted_urls(text).gsub(/\s+/, " ").strip.slice(0, max_len)
      end

      def strip_unallowlisted_urls(text)
        text.gsub(URL_REGEX) do |match|
          allowlisted_url?(match) ? match : ""
        end
      end

      def allowlisted_url?(url_str)
        return false if @allowed_url_hosts.empty?

        candidate = url_str.start_with?("//") ? "https:#{url_str}" : url_str
        candidate = "https://#{candidate}" unless candidate.match?(/\A[a-z][a-z0-9+.-]*:/i)
        uri = URI.parse(candidate)
        uri.is_a?(URI::HTTPS) && @allowed_url_hosts.include?(uri.host&.downcase)
      rescue URI::InvalidURIError
        false
      end

      def valid_date(value)
        ValidationConstants.normalize_iso_date(self.class.scrub_string(value).strip)
      end

      # Publication date is identity metadata only: strict ISO and within
      # +/-12 months of the scan date (anchored to Date.today, never the
      # title-derived anchor_year), otherwise nil so callers fall back.
      def sanitize_newsletter_date(value)
        iso = valid_date(value)
        return nil unless iso

        date = Date.iso8601(iso)
        date.iso8601 if date.between?(Date.today << 12, Date.today >> 12)
      rescue Date::Error
        nil
      end

      def valid_time(value)
        ValidationConstants.normalize_time(self.class.scrub_string(value).strip)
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
