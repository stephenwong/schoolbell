# frozen_string_literal: true

require_relative "../to_dos"

module SchoolBell
  module ViewHelpers
    # The words on This week (BL-036). `row` is a WeekPlan::Row.
    module WeekHelpers
      def week_day_heading(date, today:)
        near = { 0 => "Today, ", 1 => "Tomorrow, " }[(date - today).to_i]
        "#{near}#{date.strftime("%A %-d %b")}"
      end

      def week_short_date(date) = date.strftime("%a %-d %b")

      # When it is on that day. Nil for a routine, whose time is only its
      # reminder's, and for a due date.
      def week_row_time(row)
        return unless row.kind == :event

        time = week_row_start(row)
        row.until_date ? "#{time} until #{week_short_date(row.until_date)}" : time
      end

      # The day of the event that a due row belongs to.
      def week_event_date(row)
        date = parse_iso_date(row.record[:start_date]) if row.kind == :due
        week_short_date(date) if date && date != row.date
      end

      # [lead, wording] for a row that says what to do, or nil.
      def week_to_do(row, overdue: false)
        return unless row.kind == :due || row.to_do

        wording = ToDos.wording(row.record)
        return [week_bare_to_do(row, overdue), nil] unless wording

        lead = row.kind == :due ? "Due" : ["Action", week_due_later(row)].compact.join(", ")
        ["#{overdue ? week_was_due(row) : lead}:", wording]
      end

      private

      def week_bare_to_do(row, overdue)
        return week_was_due(row) if overdue
        return "To-do" if row.to_do == :done

        return "Action due" if row.kind == :due

        week_due_later(row)&.then { |due| "Action #{due}" } || "Action needed"
      end

      # For an event whose to-do isn't due until after its own day.
      def week_due_later(row)
        due = ToDos.due_date(row.record)
        "due #{week_short_date(due)}" if due && due > row.date
      end

      def week_was_due(row) = "Was due #{week_short_date(row.date)}"

      def week_row_start(row)
        record = row.record
        return "From #{format_clock_time(record[:start_time])}" if row.timed? && row.until_date
        # A finish time is about the last day, not this one.
        return format_time_range(row.until_date ? record.merge(end_time: nil) : record) unless week_under_way?(row)

        row.until_date ? "On now" : week_last_day(record)
      end

      def week_under_way?(row)
        start = parse_iso_date(row.record[:start_date])
        start && start < row.date
      end

      # It started on an earlier day, so only its finish time is about today.
      def week_last_day(record)
        finish = format_clock_time(record[:end_time]) unless record[:all_day]
        finish ? "Until #{finish}" : "Last day"
      end
    end
  end
end
