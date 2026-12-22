# frozen_string_literal: true

require "date"
require_relative "../../validation_constants"
require_relative "../../term_calendar"

module SchoolBell
  module Extraction
    class Sanitizer
      module SanitizerItems
        private

        def sanitize_event(raw, anchor_year:)
          return nil unless raw.is_a?(Hash)

          title = sanitize_text_unscrubbed(raw["title"], max_len: MAX_TITLE_LENGTH)
          start_date = valid_date_unscrubbed(raw["start_date"])
          return nil if title.empty? || start_date.nil?

          confidence = clamp_confidence(raw["confidence"])

          build_sanitized_event(raw, title, start_date, confidence, anchor_year: anchor_year)
        end

        def build_sanitized_event(raw, title, start_date, confidence, anchor_year:)
          source_quote = sanitize_text_unscrubbed(raw["source_quote"], max_len: MAX_QUOTE_LENGTH)
          corrected_start, end_date, deadline, year_needs_review = correct_year_drift_and_dates(
            start_date, valid_date_unscrubbed(raw["end_date"]),
            anchor_year: anchor_year, source_quote: source_quote, deadline: valid_date_unscrubbed(raw["deadline"])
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
          start_time = valid_time_unscrubbed(raw["start_time"])
          end_time = valid_time_unscrubbed(raw["end_time"])
          same_day = end_date.nil? || end_date == start_date
          end_time = ValidationConstants.clamp_end_time(start_time, end_time, same_day: same_day)
          [start_time, end_time]
        end

        def sanitize_routine(raw, newsletter_title:, anchor_year:)
          return nil unless raw.is_a?(Hash)

          title = sanitize_text_unscrubbed(raw["title"], max_len: MAX_TITLE_LENGTH)
          days = sanitize_days_of_week(raw["days_of_week"])
          return nil if title.empty? || days.empty?

          effective_label = optional_text(raw["effective_label"], max_len: MAX_EFFECTIVE_LABEL_LENGTH)
          term_info = TermCalendar.resolve_term_dates(
            effective_label: effective_label,
            newsletter_title: newsletter_title
          ) || {}
          source_quote = sanitize_text_unscrubbed(raw["source_quote"], max_len: MAX_QUOTE_LENGTH)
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

        def resolve_routine_dates(raw, term_info)
          raw_start = valid_date_unscrubbed(raw["start_date"])
          raw_end = valid_date_unscrubbed(raw["end_date"])
          start_date = raw_start || term_info[:start_date]
          end_date = ValidationConstants.clamp_end_date(start_date, raw_end || term_info[:end_date])
          [start_date, end_date]
        end
      end
    end
  end
end
