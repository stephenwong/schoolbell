# frozen_string_literal: true

require "date"
require_relative "days_off"
require_relative "dedup/deduper"
require_relative "field_lookup"
require_relative "item_counts"
require_relative "term_calendar"
require_relative "to_dos"
require_relative "validation_constants"
require_relative "year_groups"

module SchoolBell
  # What falls on each of the next seven days for one family (BL-036). It takes
  # saved events and routines with symbol keys, and changes nothing.
  class WeekPlan
    DAYS = 7
    QUIET_BELOW = 5
    COMING_UP = 5
    LEFT_OUT_STATUSES = %w[skipped merged].freeze

    # One line on the page. `kind` is :due, :routine, :event or :day_off, and `status`
    # is :added, :to_review or :removed (from Google Calendar). `to_do` is :open where
    # Mark done belongs, :done once ticked, and nil on every other row. `day_off` is
    # the DaysOff::Run that this row stands for, on an event's own row or on :day_off.
    Row = Data.define(:kind, :record, :date, :who, :status, :until_date, :to_do, :timed, :day_off) do
      def added? = status == :added

      # False when the start time isn't on this day, such as a camp under way.
      def timed? = timed

      def label = kind == :routine ? TermCalendar::Labels.beyond_term(record[:effective_label]) : nil

      def sort_key
        order = { due: 0, day_off: 1, routine: 2, event: 3 }.fetch(kind)
        [date, order, timed ? record[:start_time].to_s : "", record[:title].to_s.downcase]
      end
    end

    # `under_way` is true during an event listed on an earlier day, such as a camp.
    Day = Data.define(:date, :rows, :under_way) do
      def initialize(under_way: false, **) = super

      def nothing_on? = rows.empty? && !under_way && TermCalendar.school_day?(date)

      # What may go on paper or in a copied message. A day off is a parent's own
      # answer, so it goes even while its event is still to review.
      def printable_rows = rows.select { |row| row.added? || row.day_off }
    end

    attr_reader :days_off

    # `days_off` is a DaysOff for the same family and day.
    def initialize(events:, routines:, days_off:, year_groups:, today:)
      @children = days_off.rule.children
      @year_groups = year_groups
      @today = today
      @days_off = days_off
      @events, @other_events = for_family(events)
      @routines, @other_routines = for_family(routines)
    end

    def days
      @days ||= begin
        listed = with_days_off(week_rows(@events, @routines))
        by_date = listed.group_by(&:date)
        dates.map do |date|
          Day.new(date: date, rows: by_date.fetch(date, []).sort_by(&:sort_key),
                  under_way: listed.any? { |row| row.until_date && date > row.date && date <= row.until_date })
        end
      end
    end

    # Each also stays on its event's own day, without a Mark done button there.
    def overdue
      late = @events.select { |event| to_do_state(event) == :overdue }
      late.map { |event| row(:due, event, ToDos.due_date(event), to_do: :open) }.sort_by(&:sort_key)
    end

    def quiet?
      rows.uniq { |row| [row.kind, row.record.object_id] }.size < QUIET_BELOW
    end

    # The next events and due dates after the seven days, in a quiet week only.
    def coming_up
      return [] unless quiet?

      later = @events.flat_map { |event| event_rows(event) }
                     .select { |row| row.date > dates.last && !ticked_elsewhere?(row) && !listed_day_off?(row) }
      later.sort_by(&:sort_key).first(COMING_UP)
    end

    # True when a weekday in the seven days is outside term.
    def holiday? = !first_day_off.nil?

    # The day children go back. Nil when it isn't known, or there is no holiday.
    def back_on = first_day_off && TermCalendar.next_school_day(first_day_off)

    # Items in the seven days that are only for other year groups.
    def other_years_count = count_records(week_rows(@other_events, @other_routines))

    # Items in the seven days that hidden words took off the page. Takes the
    # [record, word] pairs from HiddenWords.split.
    def hidden_count(events:, routines:)
      hidden = [events, routines].map { |pairs| for_family(pairs.map(&:first)).first }
      count_records(week_rows(*hidden))
    end

    # Everything still to review, not only in the seven days.
    def review_counts
      { events: ItemCounts.notice_tab_counts(@events, today: @today)[:pending],
        routines: ItemCounts.routine_tab_counts(@routines)[:pending] }
    end

    # Items in the seven days that a printout or copied message leaves out.
    def left_out_counts
      %i[to_review removed].to_h { |status| [status, count_records(rows.select { |row| row.status == status })] }
    end

    private

    def dates = @dates ||= Array.new(DAYS) { |offset| @today + offset }

    def rows = days.flat_map(&:rows)

    def for_family(records)
      ItemCounts.partition_by_year_groups(records, default_year_groups: @year_groups)
    end

    # An item with two rows, or a routine on several days, counts once.
    def count_records(rows) = rows.map(&:record).uniq(&:object_id).size

    def first_day_off
      dates.find { |date| TermCalendar.weekday?(date) && !TermCalendar.school_day?(date) }
    end

    def week_rows(events, routines)
      events.flat_map { |event| event_rows(event) }.select { |row| in_week?(row.date) } +
        routines.flat_map { |routine| routine_rows(routine) }
    end

    # A day off is on its event's own row, or else on one more.
    def with_days_off(rows)
      others = days_off.this_week.dup
      rows = rows.map do |row|
        run = others.find { |other| row.kind == :event && other.event.equal?(row.record) && other.cover?(row.date) }
        run ? row.with(day_off: others.delete(run)) : row
      end
      rows + others.map { |run| day_off_row(run) }
    end

    def day_off_row(run)
      date = [run.first, @today].max
      Row.new(kind: :day_off, record: { title: run.title }, date: date, who: run.who, status: :added, to_do: nil,
              timed: false, until_date: (run.last if run.last > date), day_off: run)
    end

    def listed_day_off?(row) = row.kind == :event && days_off.listed?(row.record, row.date)

    def in_week?(date) = date.between?(dates.first, dates.last)

    # The event's row from today on, and a due row unless both are on one day.
    def event_rows(event)
      return [] if left_out?(event)

      day = event_day(event)
      due = due_day(event)
      due = nil if due == day
      button_day = to_do_day(due, day)
      rows = []
      rows << row(:due, event, due, to_do: due == button_day ? to_do(event) : nil) if due
      rows << event_row(event, day, to_do: day == button_day ? to_do(event) : nil) if day
      rows
    end

    def event_row(event, day, to_do:)
      last = last_day(event)
      row(:event, event, day, to_do: to_do, until_date: (last if last > day),
                              timed: timed?(event) && day == start_day(event))
    end

    def routine_rows(routine)
      return [] if left_out?(routine)

      weekdays = FieldLookup.clean_list(routine[:days_of_week]).map(&:upcase)
      on = dates.select do |date|
        weekdays.include?(ValidationConstants::WDAY_TO_WEEKDAY[date.wday]) && days_off.on?(routine, date) &&
          Dedup::Deduper.running_on?(routine, date.iso8601)
      end
      on.map { |date| row(:routine, routine, date) }
    end

    def row(kind, record, date, **details)
      who = YearGroups.who(@children, record[:year_groups])
      Row.new(kind: kind, record: record, date: date, who: who, status: FieldLookup.calendar_state(record),
              until_date: nil, to_do: nil, timed: false, day_off: nil, **details)
    end

    def left_out?(record) = LEFT_OUT_STATUSES.include?(record[:status].to_s)

    # Its first day, or today once it is under way. Nil when it is over or undated.
    def event_day(event)
      start = start_day(event)
      [start, @today].max if start && last_day(event) >= @today
    end

    def start_day(event) = TermCalendar.parse_iso_date(event[:start_date])

    def last_day(event) = NoSchool.days_of(event).last

    def timed?(event) = !event[:all_day] && !event[:start_time].to_s.strip.empty?

    def to_do_state(event) = ToDos.state(event, today: @today)

    def due_day(event)
      due = ToDos.due_date(event) unless to_do_state(event) == :none
      due if due && due >= @today
    end

    # Mark done goes on the due row, unless only the event is in the seven days.
    def to_do_day(due, day)
      return due || day unless due && day

      in_week?(day) && !in_week?(due) ? day : due
    end

    # A due date that has nothing left to do, because the event's row says Done.
    def ticked_elsewhere?(row) = row.kind == :due && row.to_do.nil? && to_do_state(row.record) == :done

    # An overdue one has its button in the overdue list.
    def to_do(event)
      state = to_do_state(event)
      state if %i[open done].include?(state)
    end
  end
end
