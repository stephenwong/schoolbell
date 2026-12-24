# frozen_string_literal: true

require_relative "labels"

module SchoolBell
  module TermCalendar
    # The dates of the terms that a routine's label, or its newsletter's title, names.
    module NamedTerms
      # `on` is the first day that counts, such as four weeks before the newsletter
      # came out. A term named without a year is the first one to end on or after
      # it, so "Term 1" in December means next year.
      # The dates are nil when the table doesn't have the terms, or when the label
      # names terms with a gap between them.
      # `starts_on` is the routine's own first day: with no term in its label, a
      # routine that starts after the newsletter's term belongs to the one it starts in.
      # A label that names weeks too ("Term 4 Weeks 5 to 10") gives only those weeks.
      def resolve_term_dates(effective_label: nil, newsletter_title: nil, starts_on: nil, on: Date.today)
        named = named_term_dates(effective_label, newsletter_title, starts_on, on)
        named && within_weeks(named, Labels.week_range(effective_label))
      end

      private

      def named_term_dates(effective_label, newsletter_title, starts_on, on)
        numbers = Labels.terms(effective_label)
        if numbers.empty?
          return following_term_dates(newsletter_title, on) if Labels.next_term?(effective_label)

          return title_term_dates(newsletter_title, parse_iso_date(starts_on), on)
        end

        years = Labels.years(effective_label)
        term_dates(numbers, *(years.empty? ? next_term_run(numbers, on) : printed_term_run(years, numbers, on)))
      end

      # Week 1 is the week the term starts in. Week numbers start again each term, so
      # they say nothing about several terms.
      def within_weeks(dates, weeks)
        term = derive_term(parse_iso_date(dates[:start_date])) if weeks
        return dates unless term && term == derive_term(parse_iso_date(dates[:end_date]))

        term = find_term(term[:year], term[:term])
        first, last = weeks_of_term(term, *weeks)
        first ? dates.merge(start_date: first.iso8601, end_date: last.iso8601) : dates
      end

      # From the Monday of the first week to the Friday of the last, or nil when the
      # term doesn't have those weeks.
      def weeks_of_term(term, first_week, last_week)
        week_one = monday_of(term[:start])
        week_count = ((term[:finish] - week_one).to_i / 7) + 1
        first_week ||= 1
        last_week ||= week_count
        return nil unless first_week.between?(1, last_week) && last_week <= week_count

        first = [week_one + ((first_week - 1) * 7), term[:children_start]].max
        last = [week_one + ((last_week - 1) * 7) + 4, term[:finish]].min
        [first, last] if first <= last
      end

      # "Next term": the one after the newsletter's. Blank when its title names none.
      def following_term_dates(title, date)
        number = Labels.term(title)
        term, = next_term_run([number], date) if number
        return { effective_label: nil, start_date: nil, end_date: nil } unless term

        following = (number % 4) + 1
        term_dates([following], *term_run(term[:start].year + (following == 1 ? 1 : 0), [following]))
      end

      def title_term_dates(title, starts_on, date)
        number = Labels.term(title)
        return nil unless number

        term, = next_term_run([number], date)
        return term_dates([number], term, term) unless term && starts_on && starts_on > term[:finish]

        later = derive_term(starts_on)
        later && term_dates([later[:term]], *term_run(later[:year], [later[:term]]))
      end

      def term_dates(numbers, first = nil, last = nil)
        {
          effective_label: "Term #{numbers.join(" and ")}",
          start_date: first&.fetch(:children_start)&.iso8601,
          end_date: last&.fetch(:finish)&.iso8601
        }
      end

      # The first and last of several terms that follow each other from `year`.
      # Term 1 after Term 4 (a summer sport) is in the next year.
      def term_run(year, numbers)
        return nil unless numbers.each_cons(2).all? { |number, following| following == (number % 4) + 1 }

        last_year = numbers.last < numbers.first ? year + 1 : year
        run = [find_term(year, numbers.first), find_term(last_year, numbers.last)]
        run if run.all?
      end

      # "Term 4 and Term 1 2027" starts in 2026, unless that summer was already over.
      def printed_term_run(years, numbers, date)
        summer = term_run(years.first - 1, numbers) if years.one? && numbers.last < numbers.first
        summer && summer.last[:finish] >= date ? summer : term_run(years.first, numbers)
      end

      def next_term_run(numbers, date)
        return nil unless NSW_TERMS.key?(date.year)

        ((date.year - 1)..(date.year + 1)).filter_map { |year| term_run(year, numbers) }
                                          .find { |_first, last| last[:finish] >= date }
      end
    end
  end
end
