# frozen_string_literal: true

require "date"

module SchoolBell
  module Ingestion
    # Parses the day/month printed in a newsletter heading (e.g. "Newsletter
    # 24th November, Term 4 Week 7") into an ISO8601 date String, or nil when
    # the heading carries no parseable day-first date. A printed year is used
    # as-is; a yearless date resolves to its most recent occurrence on or
    # before the reference (scan) date.
    module HeadingDateParser
      MONTH_NUMBERS = {
        "january" => 1, "jan" => 1, "february" => 2, "feb" => 2,
        "march" => 3, "mar" => 3, "april" => 4, "apr" => 4, "may" => 5,
        "june" => 6, "jun" => 6, "july" => 7, "jul" => 7,
        "august" => 8, "aug" => 8, "september" => 9, "sept" => 9, "sep" => 9,
        "october" => 10, "oct" => 10, "november" => 11, "nov" => 11,
        "december" => 12, "dec" => 12
      }.freeze

      MONTH_ALTERNATION = MONTH_NUMBERS.keys.sort_by { |name| -name.length }.join("|").freeze
      DATE_REGEX = /\b(\d{1,2})(?:st|nd|rd|th)?\s+(#{MONTH_ALTERNATION})\b(?:\s*,?\s*(\d{4}))?/i
      MAX_YEAR_WALK_BACK = 8

      class << self
        def parse(heading, reference_date:)
          text = heading.to_s.strip
          return nil if text.empty? || reference_date.nil?

          offset = 0
          while (match = DATE_REGEX.match(text, offset))
            result = date_for_match(match, reference_date)
            return result if result

            offset = match.end(0)
          end
          nil
        end

        private

        def date_for_match(match, reference_date)
          day = match[1].to_i
          month = MONTH_NUMBERS[match[2].downcase]
          return nil unless month

          printed_year = match[3]
          return safe_date(printed_year.to_i, month, day)&.iso8601 if printed_year

          yearless_date(day, month, reference_date)
        end

        def yearless_date(day, month, reference_date)
          reference_date.year.downto(reference_date.year - MAX_YEAR_WALK_BACK) do |year|
            candidate = safe_date(year, month, day)
            return candidate.iso8601 if candidate && candidate <= reference_date
          end
          nil
        end

        def safe_date(year, month, day)
          Date.new(year, month, day)
        rescue Date::Error
          nil
        end
      end
    end
  end
end
