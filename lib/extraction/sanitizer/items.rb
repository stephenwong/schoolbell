# frozen_string_literal: true

require "date"
require_relative "../../validation_constants"
require_relative "../../term_calendar"

module SchoolBell
  module Extraction
    class Sanitizer
      module SanitizerItems
        # In the holidays "Term 3" is the term that has just ended, not next year's.
        DAYS_A_TERM_STAYS_CURRENT = 28

        private

        def sanitize_event(raw, issued_on:)
          return nil unless raw.is_a?(Hash)

          title = sanitize_text_unscrubbed(raw["title"], max_len: MAX_TITLE_LENGTH)
          start_date = valid_date_unscrubbed(raw["start_date"])
          return nil if title.empty? || start_date.nil?

          confidence = clamp_confidence(raw["confidence"])

          build_sanitized_event(raw, title, start_date, confidence, issued_on: issued_on)
        end

        def build_sanitized_event(raw, title, start_date, confidence, issued_on:)
          source_quote = sanitize_text_unscrubbed(raw["source_quote"], max_len: MAX_QUOTE_LENGTH)
          corrected_start, end_date, deadline, year_needs_review = correct_year_drift_and_dates(
            start_date, valid_date_unscrubbed(raw["end_date"]),
            issued_on: issued_on, source_quote: source_quote, deadline: valid_date_unscrubbed(raw["deadline"])
          )
          corrected_start, end_date, moved = coming_dates(corrected_start, end_date, issued_on, source_quote)
          deadline, deadline_needs_review = check_event_deadline(
            deadline, end_date || corrected_start, issued_on: issued_on, source_quote: source_quote
          )
          far_future_review = far_future_date?(corrected_start, end_date, deadline, issued_on.year)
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
            **sanitize_prep(raw),
            "action_required" => optional_text(raw["action_required"], max_len: MAX_ACTION_LENGTH),
            "deadline" => deadline,
            "confidence" => confidence,
            "needs_review" => confidence < REVIEW_THRESHOLD || year_needs_review || moved ||
              deadline_needs_review || far_future_review,
            "source_quote" => source_quote,
            "section_name" => optional_text(raw["section_name"], max_len: MAX_SECTION_LENGTH)
          }
        end

        # What the newsletter states beats the model's own idea.
        def sanitize_prep(raw)
          notes = optional_text(raw["prep_notes"], max_len: MAX_PREP_NOTES_LENGTH)
          idea = optional_text(raw["prep_idea"], max_len: MAX_PREP_IDEA_LENGTH) unless notes
          { "prep_notes" => notes, "prep_idea" => idea }
        end

        # "Back on 29 January" in a December issue names no weekday to prove that it is
        # next year's. An event that long ago is hardly news, so it moves, and a
        # parent is asked to check.
        def coming_dates(start_date, end_date, issued_on, quote)
          date = Date.iso8601(start_date)
          next_date = shift_date_year(date, date.year + 1)
          long_over = issued_on - date > HALF_YEAR_DAYS && (end_date.nil? || end_date < issued_on.iso8601)
          unless next_date && long_over && !names_weekday?(quote, date) && prints_without_year?(quote, date)
            return [start_date, end_date, false]
          end

          [next_date.iso8601, end_date && shift_date_year(Date.iso8601(end_date), date.year + 1)&.iso8601, true]
        end

        def names_weekday?(quote, date)
          !printed_weekday(quote, date).nil? || weekdays_in(quote).include?(date.wday) || sure_weekdays_in(quote).any?
        end

        def prints_without_year?(quote, date)
          quote.match?(/\b#{date.day}(?!\d)/) && quote.match?(/\b#{date.strftime("%b")}/i) &&
            !quote.match?(/\b#{date.year}\b/)
        end

        def check_event_deadline(deadline, event_end, issued_on:, source_quote:)
          return [deadline, false] if deadline.nil?
          return [nil, true] if deadline > event_end

          date = Date.iso8601(deadline)
          last_day = Date.iso8601(event_end)
          return [deadline, false] if date >= issued_on || last_day - date <= HALF_YEAR_DAYS
          return [deadline, false] if source_quote.match?(/\b#{date.strftime("%Y")}\b/)

          fitted = latest_year_up_to(date, last_day)
          [fitted.iso8601, fitted != date || date.year < issued_on.year]
        end

        # The model can put a past year on the deadline alone. One that had passed when
        # the newsletter came out, long before the event, belongs to the last year
        # that still puts it before the event ends.
        def latest_year_up_to(date, last_day)
          [last_day.year, last_day.year - 1].filter_map { |year| shift_date_year(date, year) }
                                            .find { |day| day <= last_day } || date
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

        def sanitize_routine(raw, newsletter_title:, issued_on:)
          return nil unless raw.is_a?(Hash)

          title = sanitize_text_unscrubbed(raw["title"], max_len: MAX_TITLE_LENGTH)
          days = sanitize_days_of_week(raw["days_of_week"])
          return nil if title.empty? || days.empty?

          source_quote = sanitize_text_unscrubbed(raw["source_quote"], max_len: MAX_QUOTE_LENGTH)
          dates = routine_dates(raw, days: days, source_quote: source_quote, newsletter_title: newsletter_title,
                                     issued_on: issued_on)
          confidence = clamp_confidence(raw["confidence"])

          {
            "title" => title,
            "year_groups" => sanitize_year_groups(raw["year_groups"]),
            "days_of_week" => days,
            **dates.except("needs_review"),
            "source_quote" => source_quote,
            "section_name" => optional_text(raw["section_name"], max_len: MAX_SECTION_LENGTH),
            "confidence" => confidence,
            "needs_review" => confidence < REVIEW_THRESHOLD || dates["needs_review"]
          }
        end

        def routine_dates(raw, days:, source_quote:, newsletter_title:, issued_on:)
          label = optional_text(raw["effective_label"], max_len: MAX_EFFECTIVE_LABEL_LENGTH)
          start_date = valid_date_unscrubbed(raw["start_date"])
          end_date = valid_date_unscrubbed(raw["end_date"])
          # An end date the model gave but that can't be right is left out, not replaced.
          end_given = !end_date.nil?
          # A "Term 1 2027" newsletter that comes out in December is about 2027's terms.
          titled_start = TermCalendar.titled_term_start(newsletter_title)
          term_on = [issued_on, titled_start].compact.max - DAYS_A_TERM_STAYS_CURRENT
          # Only the dates the model gave can have the wrong year. A term's never do:
          # "Terms 4 and 1" in a Term 1 newsletter started last year.
          unless in_named_terms?(start_date, label, term_on, source_quote)
            start_date, end_date, _, year_needs_review = correct_year_drift_and_dates(
              start_date, end_date, issued_on: issued_on, source_quote: source_quote
            )
          end
          term_info = TermCalendar.resolve_term_dates(
            effective_label: label, newsletter_title: newsletter_title, starts_on: start_date, on: term_on
          ) || {}
          end_date = last_routine_day(start_date, term_info[:end_date]) unless end_given
          start_date, end_date, unsure = check_routine_dates(
            start_date || term_info[:start_date], end_date, term_info, days: days, issued_on: issued_on
          )
          # "Next term" would be wrong by the time it comes.
          label = nil if term_info[:effective_label] && TermCalendar::Labels.next_term?(label)
          { "effective_label" => label || term_info[:effective_label], "start_date" => start_date,
            "end_date" => end_date, "needs_review" => year_needs_review || unsure || (end_given && end_date.nil?) }
        end

        # A start after the weeks in the label can still be in their term.
        def last_routine_day(start_date, last_day)
          last_day && start_date.to_s > last_day ? TermCalendar.term_end(last_day) : last_day
        end

        # False too when the weekday printed beside the date shows that its year is wrong.
        def in_named_terms?(date, label, term_on, source_quote)
          first, last = TermCalendar.resolve_term_dates(effective_label: label, on: term_on)
                                    &.values_at(:start_date, :end_date)
          return false if date.nil? || first.nil? || !date.between?(first, last)

          day = Date.iso8601(date)
          !unexplained_weekday?(printed_weekday(source_quote, day), day)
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

        # The first and last day, and whether a parent should check them.
        def check_routine_dates(start_date, end_date, term_info, days:, issued_on:)
          end_date = ValidationConstants.clamp_end_date(start_date, end_date)
          start_date, end_date, old_dates = replace_old_term_dates(start_date, end_date, term_info, issued_on)
          start_date, end_date, end_needs_review = guard_routine_end_date(start_date, end_date, days)
          undated = term_info.any? && (start_date.nil? || end_date.nil?)
          unsure = undated || far_future_date?(start_date, end_date, issued_on.year)
          [start_date, end_date, old_dates || end_needs_review || unsure]
        end

        # "Term 1 from 3 February" in a December issue, answered with last
        # February: use the coming term's dates and ask a parent to check.
        def replace_old_term_dates(start_date, end_date, term_info, issued_on)
          term_start = term_info[:start_date]
          next_year = term_start && issued_on.year < Date.iso8601(term_start).year
          return [start_date, end_date, false] unless next_year && start_date < issued_on.iso8601

          [term_start, ValidationConstants.clamp_end_date(term_start, end_date) || term_info[:end_date], true]
        end
      end
    end
  end
end
