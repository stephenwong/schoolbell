# frozen_string_literal: true

require "date"

module SchoolBell
  module TermCalendar
    NSW_TERMS = {
      2025 => [
        { term: 1, start: Date.new(2025, 2, 3), finish: Date.new(2025, 4, 11) },
        { term: 2, start: Date.new(2025, 4, 28), finish: Date.new(2025, 7, 4) },
        { term: 3, start: Date.new(2025, 7, 21), finish: Date.new(2025, 9, 26) },
        { term: 4, start: Date.new(2025, 10, 13), finish: Date.new(2025, 12, 19) }
      ].freeze,
      2026 => [
        { term: 1, start: Date.new(2026, 2, 2), finish: Date.new(2026, 4, 2) },
        { term: 2, start: Date.new(2026, 4, 20), finish: Date.new(2026, 7, 3) },
        { term: 3, start: Date.new(2026, 7, 20), finish: Date.new(2026, 9, 25) },
        { term: 4, start: Date.new(2026, 10, 12), finish: Date.new(2026, 12, 18) }
      ].freeze,
      2027 => [
        { term: 1, start: Date.new(2027, 2, 1), finish: Date.new(2027, 4, 9) },
        { term: 2, start: Date.new(2027, 4, 26), finish: Date.new(2027, 7, 2) },
        { term: 3, start: Date.new(2027, 7, 19), finish: Date.new(2027, 9, 24) },
        { term: 4, start: Date.new(2027, 10, 11), finish: Date.new(2027, 12, 17) }
      ].freeze
    }.freeze

    TBD_GROUP = { key: "tbd", label: "Date TBC", date_range: "" }.freeze
    TERM_REGEX = /\bTerm\s*([1-4])\b/i
    YEAR_REGEX = /\b(20\d{2})\b/

    def self.resolve_term_dates(effective_label: nil, newsletter_title: nil, fallback_year: Date.today.year)
      term_num = extract_term_number(effective_label) || extract_term_number(newsletter_title)
      return nil unless term_num

      year = extract_year(effective_label) || extract_year(newsletter_title) || fallback_year
      match = NSW_TERMS[year]&.find { |t| t[:term] == term_num } || {}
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
        label: label_for(monday, sunday),
        date_range: format_range(monday, sunday)
      }
    end

    def self.label_for(monday, sunday)
      terms = NSW_TERMS[monday.year]
      return "Week of #{monday.strftime("%-d %b")}" unless terms

      match = terms.find { |t| monday <= t[:finish] && sunday >= t[:start] }
      return "School Holidays" unless match

      term_monday = monday_of(match[:start])
      week_num = ((monday - term_monday).to_i / 7) + 1
      "Term #{match[:term]} · Week #{week_num}"
    end

    def self.format_range(monday, sunday)
      if monday.year != sunday.year
        "#{monday.strftime("%-d %b %Y")} – #{sunday.strftime("%-d %b %Y")}"
      elsif monday.month == sunday.month
        "#{monday.day}–#{sunday.day} #{monday.strftime("%b %Y")}"
      else
        "#{monday.strftime("%-d %b")} – #{sunday.strftime("%-d %b %Y")}"
      end
    end

    def self.monday_of(date)
      date - ((date.wday + 6) % 7)
    end

    def self.parse_iso_date(iso_date)
      Date.iso8601(iso_date.to_s.strip)
    rescue Date::Error
      nil
    end
  end
end
