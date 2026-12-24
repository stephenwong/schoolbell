# frozen_string_literal: true

require "date"

module SchoolBell
  module Ingestion
    # Parses the day/month printed in a newsletter heading (e.g. "Newsletter
    # 24th November, Term 4 Week 7") into an ISO8601 date String, or nil when
    # the heading carries no parseable day-first date. A printed year is used
    # as-is; a yearless date resolves to its most recent occurrence up to a
    # month after the reference (scan) date, because an issue can go online
    # before the date it prints, or name a coming event in its heading.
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
      # "8th December", "8 th of December" (from 8<sup>th</sup>) or "8 Dec., 2026".
      DATE_REGEX = /\b(\d{1,2})(\s?(?:st|nd|rd|th))?\s+(?:of\s+)?(#{MONTH_ALTERNATION})\b\.?
                    (?:\s*,?\s*(\d{4}))?/ix
      # "Week 10 December 2026" names a week and a month, not the 10th. There is
      # no Term 5 or Week 12, so "End of Term 18 December" does name the 18th.
      NOT_A_DAY_REGEX = /(?:\bterm\s[1-4]|\b(?:week|wk)\.?\s(?:\d|1[01])|
                         \b(?:issue|edition|volume|vol|no|number)\.?\s?\d{1,2}|\#\d{1,2})\z/ix
      # In "8 December, Term 4 Week 9, 2025" only the term and week come before the
      # year. The year in "Annual Report 2025" or "2025 Annual Report" isn't the newsletter's.
      LATER_YEAR_REGEX = /\A(?:\W|(?:term|week|wk|t|w)\W?\d{1,2}\b)*(20\d{2})\b(?!\s+[a-z])/i
      MAX_YEAR_WALK_BACK = 8
      MAX_DAYS_EARLY = 31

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
          day_text, ordinal, month_name, printed_year = match.captures
          # "8th" is always a day, whatever comes before it.
          return nil if ordinal.nil? && NOT_A_DAY_REGEX.match?("#{match.pre_match}#{day_text}")

          day = day_text.to_i
          month = MONTH_NUMBERS[month_name.downcase]
          return nil unless month

          return safe_date(printed_year.to_i, month, day)&.iso8601 if printed_year

          date_with_later_year(match, day, month, reference_date) || yearless_date(day, month, reference_date)
        end

        # "30 November - 4 December 2026" prints the year once, at the end. Any
        # other year there ("Enrolments for 2027") is about something else.
        def date_with_later_year(match, day, month, reference_date)
          last = DATE_REGEX.match(match.post_match)
          range_year = last && last[4]
          year = (range_year || match.post_match[LATER_YEAR_REGEX, 1])&.to_i
          return unless year

          year -= 1 if range_year && MONTH_NUMBERS[last[3].downcase] < month
          date = safe_date(year, month, day)
          earliest = reference_date.year - MAX_YEAR_WALK_BACK
          date.iso8601 if date && year >= earliest && date <= reference_date + MAX_DAYS_EARLY
        end

        def yearless_date(day, month, reference_date)
          latest = reference_date + MAX_DAYS_EARLY
          latest.year.downto(latest.year - MAX_YEAR_WALK_BACK) do |year|
            candidate = safe_date(year, month, day)
            return candidate.iso8601 if candidate && candidate <= latest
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
