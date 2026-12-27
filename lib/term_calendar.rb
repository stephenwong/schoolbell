# frozen_string_literal: true

require "date"
require_relative "term_calendar/labels"
require_relative "term_calendar/named_terms"
require_relative "term_calendar/school_days"

module SchoolBell
  module TermCalendar
    extend NamedTerms
    extend SchoolDays

    # NSW Eastern division term dates for government schools, from the
    # department's calendar pages (checked 2026-12-24). Refresh this table when
    # it publishes new years; unmapped years fall back to "Week of …" labels.
    #
    # Each term is its first day, its last day and, where the page lists them,
    # the first day children attend. The first day includes staff-only days,
    # because schools count Week 1 from it. Routines start with the children.
    def self.build_terms(rows)
      rows.each_with_index.map do |row, idx|
        start, finish, children_start = row.map { |iso| Date.iso8601(iso) }
        { term: idx + 1, start: start, finish: finish, children_start: children_start || start }.freeze
      end.freeze
    end

    NSW_TERMS = {
      2025 => build_terms([%w[2025-01-31 2025-04-11 2025-02-06], %w[2025-04-28 2025-07-04],
                           %w[2025-07-21 2025-09-26], %w[2025-10-13 2025-12-19]]),
      2026 => build_terms([%w[2026-01-27 2026-04-02 2026-02-02], %w[2026-04-20 2026-07-03],
                           %w[2026-07-20 2026-09-25], %w[2026-10-12 2026-12-18]]),
      2027 => build_terms([%w[2027-01-28 2027-04-09 2027-02-03], %w[2027-04-27 2027-07-02 2027-04-29],
                           %w[2027-07-19 2027-09-24 2027-07-20], %w[2027-10-11 2027-12-17]]),
      2028 => build_terms([%w[2028-01-31 2028-04-07], %w[2028-04-24 2028-07-07],
                           %w[2028-07-24 2028-09-29], %w[2028-10-16 2028-12-21]]),
      2029 => build_terms([%w[2029-01-29 2029-04-13], %w[2029-04-30 2029-07-06],
                           %w[2029-07-23 2029-09-28], %w[2029-10-15 2029-12-20]]),
      2030 => build_terms([%w[2030-01-31 2030-04-12], %w[2030-04-29 2030-07-05],
                           %w[2030-07-22 2030-09-27], %w[2030-10-14 2030-12-19]])
    }.freeze

    TITLE_LEAD_DAYS = 90
    TBD_GROUP = { key: "tbd", label: "Date TBC", date_range: "" }.freeze

    # When a newsletter came out, as nearly as it says: its printed date, else the
    # term or year in its title, else today. Its title can name a term still to
    # come, but the newsletter itself is already out.
    def self.issue_date(printed: nil, title: nil, today: Date.today)
      parse_iso_date(printed) || [title_date(title, today), today].compact.min
    end

    # Puts newsletters in order: by the printed date, else by the term and week in
    # the heading. Nil when it has neither, or when that week is still to come:
    # "Term 1 Week 8" in November is an old issue. The year of a term can be a
    # guess, so don't use this to tell which issue a page is.
    def self.order_date(printed:, heading:, today: Date.today)
      date = parse_iso_date(printed)
      week = Labels.week(heading)
      return date if date || week.nil? || Labels.term(heading).nil?

      start = title_date(heading, today)
      week_start = monday_of(start) + ((week - 1) * 7) if start
      week_start if week_start && week_start <= today + 7
    end

    # The first day of the term in a title that prints its year too ("Term 1 2027").
    def self.titled_term_start(title)
      find_term(Labels.term_year(title), Labels.term(title))&.fetch(:start)
    end

    # A newsletter can name a term a few months early, but not a later year: that
    # is next year's intake or a postcode, unless it is printed with the term
    # ("Term 1 2027"). This year without a term says nothing more than today does.
    # A past year alone is read from February, so that the term that ended just
    # before the newsletter isn't the year before's.
    def self.title_date(title, today)
      named = titled_term_start(title)
      return named if named

      year = Labels.year(Labels.without_postcode(title))
      years = [year, *((today.year - 1)..(today.year + 1))].compact.uniq
      starts = years.filter_map { |yr| find_term(yr, Labels.term(title))&.fetch(:start) }
      starts = starts.select { |start| start <= today + TITLE_LEAD_DAYS }
      printed = starts.find { |start| start.year == year }
      return printed if printed

      year && year < today.year ? Date.new(year, 2, 1) : starts.max
    end
    private_class_method :title_date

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
    # custom labels, then no-term routines. Only a term in the table has dates
    # of its own: routines under any other heading can each have different ones.
    def self.term_group_for(routine, today: Date.today)
      label_text = clean_utf8_text(routine_value(routine, :effective_label))
      start_date = parse_iso_date(routine_value(routine, :start_date))
      end_date = parse_iso_date(routine_value(routine, :end_date))

      identity = term_identity(label_text, start_date, end_date, today)
      return fallback_group_hash(label_text) unless identity[:term]

      term_group_hash(identity[:term], identity[:year], today)
    end

    def self.term_identity(label_text, start_date, end_date, today)
      numbers = Labels.terms(label_text)
      if numbers.one?
        year = Labels.year(label_text) || labeled_term_year(numbers.first, start_date, end_date)
        return { term: numbers.first, year: year }
      end

      latest_started_term(start_date, end_date, today) || derive_term(start_date) || derive_term(end_date) ||
        { term: nil, year: nil }
    end

    # A routine that runs over several terms belongs to the latest one to have
    # started, or to its first before then.
    def self.latest_started_term(start_date, end_date, today)
      return nil unless start_date && end_date

      running = NSW_TERMS.values.flatten.select { |term| term[:start] <= end_date && term[:finish] >= start_date }
      match = running.rfind { |term| term[:start] <= today } || running.first
      match && { term: match[:term], year: match[:start].year }
    end
    private_class_method :latest_started_term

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

    # The last day of the term that a day is in.
    def self.term_end(iso_date)
      term = derive_term(parse_iso_date(iso_date))
      term && find_term(term[:year], term[:term])[:finish].iso8601
    end

    def self.value_for(record, key)
      return nil unless record.respond_to?(:[])

      record[key] || record[key.to_s]
    end

    class << self
      alias routine_value value_for
    end

    def self.term_group_hash(term_num, year, today)
      match = find_term(year, term_num)
      {
        key: year ? "term-#{year}-#{term_num}" : "term-#{term_num}",
        label: year ? "Term #{term_num} · #{year}" : "Term #{term_num}",
        date_range: match ? format_date_range(match[:start], match[:finish]) : "",
        current: !match.nil? && today.between?(match[:start], match[:finish]),
        sort_key: term_sort_key(year, term_num, match)
      }
    end

    def self.term_sort_key(year, term_num, match)
      return [1, "", term_num] unless year

      [0, match ? match[:start].iso8601 : "#{year}-01-01", term_num]
    end

    def self.fallback_group_hash(label_text)
      group = if label_text.empty?
                { key: "no-term", label: "No term set", sort_key: [3, "", 0] }
              else
                { key: "label-#{label_text.downcase}", label: label_text, sort_key: [2, label_text.downcase, 0] }
              end
      group.merge(date_range: "", current: false)
    end
  end
end
