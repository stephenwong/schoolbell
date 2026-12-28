# frozen_string_literal: true

require "date"
require_relative "../field_lookup"
require_relative "../item_counts"
require_relative "../term_calendar"
require_relative "../to_dos"
require_relative "../validation_constants"
require_relative "../year_groups"

module SchoolBell
  module ViewHelpers
    module NoticeRoutinePresenter
      module_function

      def date_tile_tone(notice)
        record = YearGroups.symbolize_keys(notice)
        return "coral" if notice_action_required?(record) && record[:to_do_done_at].to_s.empty?
        return "marigold" if record[:needs_review]
        return "teal" if %w[approved synced].include?(record[:status])
        return "marigold" if record[:status].to_s == "pending"

        %w[teal marigold coral][record[:title].to_s.bytes.sum % 3]
      end

      def notice_action_required?(notice)
        ItemCounts.notice_action_required?(notice)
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
          "data-term-sort-key" => group[:sort_key].join("|"),
          "data-needs-review" => routine_needs_review?(record).to_s
        }
      end

      # needs_review already covers low confidence, and is cleared once the
      # routine is added. Confidence decides only for routines saved without it.
      def routine_needs_review?(record)
        return record[:needs_review] == true unless record[:needs_review].nil?

        !record[:confidence].nil? && record[:confidence].to_f < ValidationConstants::REVIEW_THRESHOLD
      end

      def notice_tab_counts(notices, today: Date.today, default_year_groups: [], show_all: false)
        ItemCounts.notice_tab_counts(
          notices, today: today, default_year_groups: default_year_groups, show_all: show_all
        )
      end

      def routine_tab_counts(routines, default_year_groups: [], show_all: false)
        ItemCounts.routine_tab_counts(routines, default_year_groups: default_year_groups, show_all: show_all)
      end

      # `possible_duplicate` is true only when the card says so, which it doesn't
      # for one whose other event is hidden (BL-043).
      def notice_card_data_attrs(notice, today: Date.today, possible_duplicate: false)
        record = YearGroups.symbolize_keys(notice)
        week = TermCalendar.week_group_for(record[:start_date])
        { "data-status" => record[:status].to_s, "data-start-date" => record[:start_date].to_s,
          "data-end-date" => record[:end_date].to_s,
          "data-end-date-edited" => Array(record[:edited_fields]).include?("end_date").to_s,
          "data-start-time" => record[:start_time].to_s,
          "data-year-groups" => YearGroups.notice_year_group_attr(record),
          "data-action-required" => notice_action_required?(record).to_s,
          "data-needs-review" => (record[:needs_review] == true).to_s,
          "data-possible-duplicate" => possible_duplicate.to_s,
          "data-week-key" => week[:key], "data-week-label" => week[:label],
          "data-week-range" => week[:date_range] }.merge(to_do_data_attrs(record, today))
      end

      def to_do_data_attrs(record, today)
        { "data-todo-state" => ToDos.state(record, today: today).to_s,
          "data-due-date" => ToDos.due_date(record)&.iso8601.to_s,
          "data-has-reminder" => FieldLookup.reminder?(record).to_s,
          "data-calendar-linked" => FieldLookup.calendar_linked?(record).to_s }
      end

      # What the page asks before an entry is removed (public/js/own-changes.js).
      def calendar_remove_question(record, skip: false)
        named = "“#{record[:title]}”"
        removed = skip ? "Skip #{named} and remove it" : "Remove #{named}"
        removed = "#{removed} and its reminder" if FieldLookup.reminder?(record)
        "#{removed} from Google Calendar for everyone who shares it? Anything typed there by hand is lost."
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
