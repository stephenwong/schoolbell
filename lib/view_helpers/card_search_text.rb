# frozen_string_literal: true

require "date"
require_relative "../routine_words"
require_relative "../term_calendar"
require_relative "../prep_details"
require_relative "../year_groups"
require_relative "newsletter_linking_presenter"

module SchoolBell
  module ViewHelpers
    # BL-004: the text a search looks at on each event and routine card, sent
    # as data-search-text and matched in public/js/search.js. Status words and
    # times are left out on purpose. A source newsletter adds its date but not
    # its term and week, so "week 3" finds what is on that week.
    module CardSearchText
      # Number pairs such as "Year 5" never match across this break.
      SEPARATOR = " | "
      MAX_DAYS_LISTED = 14
      WEEKDAY_NAMES = { "MO" => "Monday", "TU" => "Tuesday", "WE" => "Wednesday", "TH" => "Thursday",
                        "FR" => "Friday" }.freeze

      module_function

      def event(notice, children: [], newsletters_by_sha: {})
        record = YearGroups.symbolize_keys(notice)
        days = event_days(record)
        join([record[:title], record[:location], record[:section_name], action_text(record), record[:own_action],
              PrepDetails.agreed(record), record[:source_quote],
              mention_texts(record), people(record, children), days.map { |day| full_date(day) }, week_labels(days),
              full_date(TermCalendar.parse_iso_date(record[:deadline])),
              NewsletterLinkingPresenter.newsletter_search_dates(record, newsletters_by_sha)])
      end

      def routine(routine, children: [], newsletters_by_sha: {})
        record = YearGroups.symbolize_keys(routine)
        # No weekday: terms end on a Friday, so "friday" would find every routine.
        dates = [record[:start_date], record[:end_date]].map do |iso|
          TermCalendar.parse_iso_date(iso)&.strftime("%-d %B %Y")
        end
        join([record[:title], record[:source_quote], weekdays(record), people(record, children), dates,
              term_label(record), record[:effective_label],
              NewsletterLinkingPresenter.newsletter_search_dates(record, newsletters_by_sha)])
      end

      def join(parts)
        parts.flatten.map { |part| part.to_s.strip }.reject(&:empty?).uniq.join(SEPARATOR)
      end

      def action_text(record)
        record[:action_required] if record[:action_required].is_a?(String)
      end

      def mention_texts(record)
        Array(record[:mentions]).map { |mention| YearGroups.symbolize_keys(mention).values_at(:quote, :section_name) }
      end

      def people(record, children)
        names = YearGroups.matching_children(children, record[:year_groups]).map { |child| child[:name] }
        [Array(record[:year_groups]), names]
      end

      # Every day of an event up to MAX_DAYS_LISTED long, or the first and last.
      def event_days(record)
        first = TermCalendar.parse_iso_date(record[:start_date])
        return [] unless first

        last = TermCalendar.parse_iso_date(record[:end_date]) || first
        return [first] if last < first

        (last - first) < MAX_DAYS_LISTED ? (first..last).to_a : [first, last]
      end

      def week_labels(days)
        return [TermCalendar::TBD_GROUP[:label]] if days.empty?

        days.map { |day| TermCalendar.week_group_for(day.iso8601)[:label] }
      end

      def weekdays(record)
        days = RoutineDays.new(record)
        names = WEEKDAY_NAMES.values_at(*days.weekdays)
        # Every card would match "weekly", so only the other choices are said.
        return names if days.weekly?

        [names, RoutineWords.how_often(record), RoutineWords.schedule(record, names: WEEKDAY_NAMES)]
      end

      def term_label(record)
        group = TermCalendar.term_group_for(record)
        group[:label] unless group[:key] == "no-term"
      end

      def full_date(date)
        date&.strftime("%A %-d %B %Y")
      end

      class << self
        private :join, :action_text, :mention_texts, :people, :event_days, :week_labels, :weekdays, :term_label,
                :full_date
      end
    end
  end
end
