# frozen_string_literal: true

require "date"

module SchoolBell
  module TermCalendar
    # NSW Eastern division term dates for government schools. The 2025–2027
    # rows are retained from the original table; 2028–2030 are from the official
    # NSW future/past calendars page (checked 2026-12-22). Refresh this table
    # when the department publishes new years; unmapped years fall back to
    # "Week of …" labels.
    def self.build_terms(pairs)
      pairs.each_with_index.map do |(start_iso, finish_iso), idx|
        { term: idx + 1, start: Date.iso8601(start_iso), finish: Date.iso8601(finish_iso) }.freeze
      end.freeze
    end

    NSW_TERMS = {
      2025 => build_terms([%w[2025-02-03 2025-04-11], %w[2025-04-28 2025-07-04],
                           %w[2025-07-21 2025-09-26], %w[2025-10-13 2025-12-19]]),
      2026 => build_terms([%w[2026-02-02 2026-04-02], %w[2026-04-20 2026-07-03],
                           %w[2026-07-20 2026-09-25], %w[2026-10-12 2026-12-18]]),
      2027 => build_terms([%w[2027-02-01 2027-04-09], %w[2027-04-26 2027-07-02],
                           %w[2027-07-19 2027-09-24], %w[2027-10-11 2027-12-17]]),
      2028 => build_terms([%w[2028-01-31 2028-04-07], %w[2028-04-24 2028-07-07],
                           %w[2028-07-24 2028-09-29], %w[2028-10-16 2028-12-21]]),
      2029 => build_terms([%w[2029-01-29 2029-04-13], %w[2029-04-30 2029-07-06],
                           %w[2029-07-23 2029-09-28], %w[2029-10-15 2029-12-20]]),
      2030 => build_terms([%w[2030-01-31 2030-04-12], %w[2030-04-29 2030-07-05],
                           %w[2030-07-22 2030-09-27], %w[2030-10-14 2030-12-19]])
    }.freeze

    TBD_GROUP = { key: "tbd", label: "Date TBC", date_range: "" }.freeze
    TERM_REGEX = /\bTerm\s*([1-4])\b/i
    YEAR_REGEX = /\b(20\d{2})\b/

    def self.resolve_term_dates(effective_label: nil, newsletter_title: nil, fallback_year: Date.today.year)
      term_num = extract_term_number(effective_label) || extract_term_number(newsletter_title)
      return nil unless term_num

      year = extract_year(effective_label) || extract_year(newsletter_title) || fallback_year
      match = find_term(year, term_num) || {}
      {
        effective_label: "Term #{term_num}",
        start_date: match[:start]&.iso8601,
        end_date: match[:finish]&.iso8601
      }
    end

    def self.extract_term_number(text)
      match = TERM_REGEX.match(text.to_s)
      match ? match[1].to_i : nil
    end

    def self.extract_year(text)
      match = YEAR_REGEX.match(text.to_s)
      match ? match[1].to_i : nil
    end

    def self.week_group_for(iso_date)
      date = parse_iso_date(iso_date)
      return TBD_GROUP unless date

      monday = monday_of(date)
      sunday = monday + 6
      {
        key: monday.iso8601,
        label: label_for(monday),
        date_range: format_date_range(monday, sunday)
      }
    end

    # The date that names a newsletter issue (ADR-016): the one printed in its
    # heading, else the effective newsletter_date (stored, else scanned).
    def self.newsletter_date(record)
      parse_iso_date(value_for(record, :newsletter_heading_date)) ||
        parse_iso_date(value_for(record, :newsletter_date))
    end

    # Shared newsletter issue week (BL-025), or nil for an undated record.
    def self.newsletter_week_key(record)
      date = newsletter_date(record)
      date && monday_of(date).iso8601
    end

    # {term:, week:} for a date in a mapped school term, else nil. A week that
    # only touches the term counts, matching label_for.
    def self.term_week_for(date)
      return nil unless date

      monday = monday_of(date)
      match = NSW_TERMS[monday.year]&.find { |t| monday <= t[:finish] && monday + 6 >= t[:start] }
      match && { term: match[:term], week: ((monday - monday_of(match[:start])).to_i / 7) + 1 }
    end

    def self.label_for(monday)
      return "Week of #{monday.strftime("%-d %b")}" unless NSW_TERMS.key?(monday.year)

      term_week = term_week_for(monday)
      term_week ? "Term #{term_week[:term]} · Week #{term_week[:week]}" : "School Holidays"
    end

    # Groups a routine under its school term. A term number in the effective
    # label wins over dates; otherwise the term is derived from the routine
    # dates. Returns {key:, label:, date_range:, current:, sort_key:} where
    # sort_key orders dated terms chronologically, then undated terms, then
    # custom labels, then no-term routines.
    def self.term_group_for(routine, today: Date.today)
      label_text = clean_utf8_text(routine_value(routine, :effective_label))
      start_date = parse_iso_date(routine_value(routine, :start_date))
      end_date = parse_iso_date(routine_value(routine, :end_date))

      identity = term_identity(label_text, start_date, end_date)
      return fallback_group_hash(label_text, start_date, end_date, today) unless identity[:term]

      match = identity[:year] ? find_term(identity[:year], identity[:term]) : nil
      range_current = term_range_and_current(match, start_date, end_date, today)
      term_group_hash(identity[:term], identity[:year], match, range_current[:range], range_current[:current])
    end

    def self.term_identity(label_text, start_date, end_date)
      term_num = extract_term_number(label_text)
      year = extract_year(label_text)
      return { term: term_num, year: year } if term_num && year
      return { term: term_num, year: labeled_term_year(term_num, start_date, end_date) } if term_num

      derived = derive_term(start_date) || derive_term(end_date)
      derived ? { term: derived[:term], year: derived[:year] } : { term: nil, year: start_date&.year }
    end

    # Prefer the year of a routine date that falls inside the labeled term
    # (matters when dates span a year boundary); fall back to any date's year.
    def self.labeled_term_year(term_num, start_date, end_date)
      in_term_year = term_year_for_date(term_num, start_date) || term_year_for_date(term_num, end_date)
      in_term_year || start_date&.year || end_date&.year
    end

    def self.term_year_for_date(term_num, date)
      return nil unless date

      match = find_term(date.year, term_num)
      date.year if match && date.between?(match[:start], match[:finish])
    end

    def self.term_range_and_current(match, start_date, end_date, today)
      range = match ? format_date_range(match[:start], match[:finish]) : routine_range(start_date, end_date)
      current = match ? today.between?(match[:start], match[:finish]) : dates_cover?(start_date, end_date, today)
      { range: range, current: current }
    end

    def self.format_date_range(start_date, finish_date)
      if start_date.year != finish_date.year
        "#{start_date.strftime("%-d %b %Y")} – #{finish_date.strftime("%-d %b %Y")}"
      elsif start_date.month == finish_date.month
        "#{start_date.day}–#{finish_date.day} #{start_date.strftime("%b %Y")}"
      else
        "#{start_date.strftime("%-d %b")} – #{finish_date.strftime("%-d %b %Y")}"
      end
    end

    def self.monday_of(date)
      date - ((date.wday + 6) % 7)
    end

    def self.clean_utf8_text(value)
      value.to_s.dup.force_encoding(Encoding::UTF_8).scrub("").strip
    end
    private_class_method :clean_utf8_text

    def self.parse_iso_date(iso_date)
      cleaned = clean_utf8_text(iso_date)
      Date.iso8601(cleaned)
    rescue Date::Error, Encoding::CompatibilityError, ArgumentError # rubocop:disable Lint/ShadowedException
      nil
    end

    def self.find_term(year, term_num)
      NSW_TERMS[year]&.find { |t| t[:term] == term_num }
    end

    def self.derive_term(date)
      return nil unless date

      match = NSW_TERMS[date.year]&.find { |t| date.between?(t[:start], t[:finish]) }
      match && { term: match[:term], year: date.year }
    end

    def self.value_for(record, key)
      return nil unless record.respond_to?(:[])

      record[key] || record[key.to_s]
    end

    class << self
      alias routine_value value_for
    end

    def self.dates_cover?(start_date, end_date, today)
      finish = end_date || start_date
      !start_date.nil? && start_date <= today && today <= finish
    end

    def self.routine_range(start_date, end_date)
      start_date && end_date ? format_date_range(start_date, end_date) : ""
    end

    def self.term_group_hash(term_num, year, match, range, current)
      {
        key: year ? "term-#{year}-#{term_num}" : "term-#{term_num}",
        label: year ? "Term #{term_num} · #{year}" : "Term #{term_num}",
        date_range: range,
        current: current,
        sort_key: term_sort_key(year, term_num, match)
      }
    end

    def self.term_sort_key(year, term_num, match)
      return [1, "", term_num] unless year

      [0, match ? match[:start].iso8601 : "#{year}-01-01", term_num]
    end

    def self.fallback_group_hash(label_text, start_date, end_date, today)
      if label_text.empty?
        { key: "no-term", label: "No term set", date_range: routine_range(start_date, end_date),
          current: dates_cover?(start_date, end_date, today), sort_key: [3, "", 0] }
      else
        { key: "label-#{label_text.downcase}", label: label_text,
          date_range: routine_range(start_date, end_date),
          current: dates_cover?(start_date, end_date, today),
          sort_key: [2, label_text.downcase, 0] }
      end
    end
  end
end
