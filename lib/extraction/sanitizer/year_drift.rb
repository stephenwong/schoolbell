# frozen_string_literal: true

require "date"
require_relative "../../validation_constants"

module SchoolBell
  module Extraction
    class Sanitizer
      module SanitizerYearDrift
        private

        def correct_drifted_year(date_str, issued_on:, source_quote:)
          date = Date.iso8601(date_str)
          anchor_year = issued_on.year
          quote = source_quote.to_s
          if date.year >= anchor_year
            date = next_year_date(date, issued_on, quote, weekdays_in(printed_weekday(quote, date))) || date
            return [date.iso8601, false, date.year]
          end

          # Four digits, so "Year 1" doesn't print the year of a stand-in 0001-01-01.
          year = date.strftime("%Y")
          return [date_str, !year_in_date_phrase?(quote, year), date.year] if quote.match?(/\b#{year}\b/)

          candidate = shift_date_year(date, anchor_year)
          weekday_match = printed_weekday(quote, date)
          return resolve_weekday_drift(date, date_str, anchor_year, candidate, weekday_match) if weekday_match

          next_date = candidate && next_year_date(candidate, issued_on, quote, weekdays_in(quote))
          return [next_date.iso8601, true, next_date.year] if next_date

          # A model often writes last year. Anything older may be a placeholder.
          unsure = other_weekday?(quote, candidate) || date.year < anchor_year - 1
          candidate ? [candidate.iso8601, unsure, anchor_year] : [date_str, true, date.year]
        end

        # "Monday 1 February" in a December issue is next year's. Only a date long
        # before the newsletter came out is checked, so a misprint can't move others.
        def next_year_date(date, issued_on, quote, weekdays)
          return if issued_on - date <= HALF_YEAR_DAYS || quote.match?(/\b#{date.year}\b/)

          next_date = shift_date_year(date, date.year + 1)
          next_date if weekdays.include?(next_date&.wday)
        end

        # The weekday printed against this date. "Friday 4 December" says nothing
        # about the 10th, nor "Monday and Tuesday from 12 October" about the 12th.
        def printed_weekday(text, date)
          [WEEKDAY_BEFORE_DATE, WEEKDAY_AFTER_DATE].each do |form|
            weekday = text[/#{format(form, day: date.day, month: date.strftime("%b"))}/i, 1]
            return weekday if weekday
          end
          nil
        end

        def unexplained_weekday?(quote, date)
          days = weekdays_in(quote)
          days.any? && !days.include?(date&.wday)
        end

        # "Sun" and "sat" are also ordinary words, as in "sun hat", so away from the
        # date they only count when they fit it.
        def other_weekday?(quote, date)
          !weekdays_in(quote).include?(date&.wday) && sure_weekdays_in(quote).any?
        end

        def sure_weekdays_in(text)
          weekdays_in(text.to_s.gsub(/\b(?:sun|sat)\b/i, " "))
        end

        def weekdays_in(text)
          text.to_s.scan(WEEKDAY_REGEX).flatten.map { |name| WEEKDAY_MAP[name.downcase] }
        end

        def year_in_date_phrase?(text, year)
          return true if text.match?(/\b#{year}-\d{2}-\d{2}\b/)

          year_match = text.match(/\b#{year}\b/)
          !year_match.nil? && near_date_mention?(text, year_match)
        end

        def near_date_mention?(text, match)
          sentence_start, sentence_end = sentence_range(text, match.begin(0))
          found = each_regex_match(text, DATE_MENTION_REGEX) do |mention|
            next unless mention.begin(0) >= sentence_start && mention.begin(0) < sentence_end

            break true if mention_gap(match, mention) <= EVIDENCE_PROXIMITY_CHARS
          end
          found == true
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

        def correct_year_drift_and_dates(start_date, end_date, issued_on:, source_quote:, deadline: nil)
          return [start_date, end_date, deadline, false] if start_date.nil?

          orig_year = Date.iso8601(start_date).year
          corrected_start, year_needs_review, target_year = correct_drifted_year(
            start_date, issued_on: issued_on, source_quote: source_quote
          )
          if target_year != orig_year
            original_end = end_date
            end_date = shift_same_drifted_year(end_date, from_year: orig_year, to_year: target_year)
            # "Reply by 18 December" for an event in February already has the right year.
            unless deadline && Date.iso8601(deadline) >= issued_on
              deadline = shift_same_drifted_year(deadline, from_year: orig_year, to_year: target_year)
            end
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
      end
    end
  end
end
