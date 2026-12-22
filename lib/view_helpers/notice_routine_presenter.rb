# frozen_string_literal: true

require "date"
require_relative "../term_calendar"
require_relative "../year_groups"

module SchoolBell
  module ViewHelpers
    module NoticeRoutinePresenter
      module_function

      def date_tile_tone(notice)
        record = YearGroups.symbolize_keys(notice)
        return "coral" if notice_action_required?(record)
        return "marigold" if record[:needs_review]
        return "teal" if %w[approved synced].include?(record[:status])

        %w[teal marigold coral][record[:title].to_s.bytes.sum % 3]
      end

      def notice_action_required?(notice)
        value = YearGroups.symbolize_keys(notice)[:action_required]
        value ? !value.to_s.strip.empty? : false
      end

      def sort_routines_by_term(routines, today: Date.today)
        Array(routines).sort_by do |routine|
          record = YearGroups.symbolize_keys(routine)
          [TermCalendar.term_group_for(record, today: today)[:sort_key], record[:title].to_s.downcase]
        end
      end

      def routine_card_data_attrs(routine, today: Date.today)
        record = YearGroups.symbolize_keys(routine)
        group = TermCalendar.term_group_for(record, today: today)
        {
          "data-routine-status" => (record[:status] || "pending").to_s,
          "data-year-groups" => YearGroups.notice_year_group_attr(record),
          "data-term-key" => group[:key],
          "data-term-label" => group[:label],
          "data-term-range" => group[:date_range],
          "data-term-current" => group[:current].to_s,
          "data-term-sort-key" => group[:sort_key].join("|")
        }
      end

      def notice_past?(notice, today: Date.today)
        record = YearGroups.symbolize_keys(notice)
        end_str = record[:end_date].to_s.strip
        start_str = record[:start_date].to_s.strip
        effective = end_str.empty? ? start_str : end_str
        return false if effective.empty?

        date = TermCalendar.parse_iso_date(effective)
        return false unless date

        date < today
      end

      def notice_tab_counts(notices, today: Date.today)
        counts = { upcoming: 0, pending: 0, approved: 0, skipped: 0, past: 0 }
        Array(notices).each do |n|
          record = YearGroups.symbolize_keys(n)
          if notice_past?(record, today: today)
            counts[:past] += 1
          else
            status = record[:status].to_s
            counts[:upcoming] += 1 unless status == "skipped"
            counts[status.to_sym] += 1 if counts.key?(status.to_sym)
          end
        end
        counts
      end

      def notice_card_data_attrs(notice)
        record = YearGroups.symbolize_keys(notice)
        week = TermCalendar.week_group_for(record[:start_date])
        { "data-status" => record[:status].to_s, "data-start-date" => record[:start_date].to_s,
          "data-end-date" => record[:end_date].to_s,
          "data-start-time" => record[:start_time].to_s,
          "data-year-groups" => YearGroups.notice_year_group_attr(record),
          "data-action-required" => notice_action_required?(record).to_s,
          "data-needs-review" => (record[:needs_review] == true).to_s,
          "data-week-key" => week[:key], "data-week-label" => week[:label],
          "data-week-range" => week[:date_range] }
      end

      def sort_notices_by_date(notices)
        Array(notices).sort_by { |notice| notice_sort_key(notice) }
      end

      # Blank dates sort last; dated notices sort descending by raw ISO bytes,
      # then ascending by start_time and title.
      def notice_sort_key(notice)
        record = YearGroups.symbolize_keys(notice)
        date = record[:start_date].to_s.strip
        tail = [record[:start_time].to_s.strip, record[:title].to_s.downcase]
        return [1, [], *tail] if date.empty?

        [0, descending_date_key(date), *tail]
      end

      def descending_date_key(iso_date)
        iso_date.bytes.map(&:-@)
      end
    end
  end
end
