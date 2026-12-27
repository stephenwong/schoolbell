# frozen_string_literal: true

require_relative "days_off/run"
require_relative "field_lookup"
require_relative "no_school"
require_relative "term_calendar"
require_relative "year_groups"

module SchoolBell
  # The days off that This week shows one family, and the reminders to arrange care
  # for them (BL-037). `rule` is the NoSchool rule, and `events` the ones that the
  # family's words leave on the page.
  class DaysOff
    SHOWN_DAYS = 7
    DAYS_AHEAD = 56
    LISTED = 5
    CARE_DAYS_BEFORE = 14
    CARE_TIME = "19:30"

    # A saved reminder whose day has no row. `school` is true if it isn't a day off now.
    OtherReminder = Data.define(:date, :school)

    attr_reader :rule

    def initialize(rule:, events:, year_groups:, today:, reminders: {})
      @rule = rule
      @events = events
      @children = rule.children
      @years = year_groups
      @today = today
      @reminders = reminders
      @evening_over = Time.now.strftime("%H:%M") >= CARE_TIME
    end

    # Whether a routine is on, as far as days off go.
    def on?(routine, date) = routine[:runs_without_school] == true || !rule.off?(date, routine[:year_groups])

    def this_week
      @this_week ||= known.select { |run| run.first <= last_shown && run.last >= @today }
    end

    # The next ones after that, including ones nobody has answered.
    def coming_up
      @coming_up ||= (known + unanswered).select { |run| run.first.between?(last_shown + 1, @today + DAYS_AHEAD) }
                                         .sort_by { |run| [run.first, run.unanswered ? 1 : 0] }.first(LISTED)
    end

    # So that an event in that list isn't shown twice. The list has it from its first
    # weekday. A day off for one child doesn't stand for a question about the other's,
    # and nor does a public holiday for one about the day after it.
    def listed?(event, date)
      asked = NoSchool.unanswered?(event)
      return false unless asked || NoSchool.counts?(event)

      days = NoSchool.days_of(event).select { |day| day >= date && TermCalendar.weekday?(day) }
      still_asked = asked ? days.reject { |day| all_off?(day) } : []
      return coming_up.any? { |run| run.event.equal?(event) && run.cover?(still_asked.first) } if still_asked.any?

      days.any? && coming_up.any? { |run| run.cover?(days.first) }
    end

    # A day that nobody has answered shows no reminder in its own row.
    def other_reminders
      shown = (this_week + coming_up).reject(&:unanswered).map(&:first)
      dates = @reminders.keys.map { |iso| Date.iso8601(iso) }.select { |date| date >= @today } - shown
      dates.sort.map { |date| OtherReminder.new(date: date, school: school?(date)) }
    end

    # The day off that a reminder can be added for, by its first day.
    def care_for(iso)
      (this_week + coming_up).find { |run| run.remind_on && run.first.iso8601 == iso }
    end

    private

    def last_shown = @today + SHOWN_DAYS - 1

    # From Monday, because a row starts on its first day even once that is over.
    def weekdays
      @weekdays ||= begin
        monday, last_monday = [@today, @today + DAYS_AHEAD].map { |date| TermCalendar.monday_of(date) }
        (monday..(last_monday + 4)).select { |date| TermCalendar.weekday?(date) }
      end
    end

    def known
      @known ||= runs(weekdays) { |date| reasons_for(date) }.map { |first, last, reasons| build(first, last, reasons) }
    end

    def unanswered
      @events.select { |event| NoSchool.unanswered?(event) && for_family?(event[:year_groups]) }.flat_map do |event|
        days = NoSchool.days_of(event) or next []
        asked = weekdays.select { |date| days.cover?(date) && !all_off?(date) }
        runs(asked) { event }.map do |first, last|
          Run.new(first: first, last: last, label: event[:title], print_label: "", who: who(event[:year_groups]),
                  event: event, names: [], unanswered: true)
        end
      end
    end

    # [first, last, reason] for each stretch with one reason. A weekend ends it.
    def runs(dates, &)
      dates.map { |date| [date, yield(date)] }.reject { |_date, reason| reason.empty? }
           .slice_when { |(date, reason), (later, other)| later > date + 1 || other != reason }
           .map { |days| [days.first.first, days.last.first, days.first.last] }
    end

    # One that covers the whole family, or else each child's own. The holiday note
    # covers ordinary holidays, and the public holidays in them.
    def reasons_for(date)
      reasons = rule.reasons_on(date).select do |reason|
        reason.from_parent? ? for_family?(reason.year_groups) : in_term?(reason, date)
      end
      whole = reasons.select { |reason| covers_family?(reason) }
      whole.any? ? [whole.min_by { |reason| preference(reason) }] : reasons
    end

    # An event that has a row of its own first, and one with no title to show last.
    def preference(reason)
      return 1 unless reason.event

      shown?(reason.event) ? 0 : 2
    end

    def school?(date) = TermCalendar.school_day?(date) && reasons_for(date).empty?

    def in_term?(reason, date) = reason.kind == :public_holiday && TermCalendar.school_day?(date)

    def all_off?(date) = reasons_for(date).any? { |reason| covers_family?(reason) } || PublicHolidays.name_on(date)

    def for_family?(year_groups)
      @years.empty? || YearGroups.matches_selected_year_groups?(year_groups, @years)
    end

    def covers_family?(reason)
      reason.everyone? || (@years.any? && (@years - YearGroups.years_covered(reason.year_groups)).empty?)
    end

    def build(first, last, reasons)
      groups = reasons.any?(&:everyone?) ? [] : reasons.flat_map(&:year_groups)
      event = reasons.first.event if reasons.one? && shown?(reasons.first.event)
      Run.new(first: first, last: last, label: label(reasons), print_label: print_label(reasons),
              who: who(groups), event: event,
              names: YearGroups.matching_children(@children, groups).map { |child| child[:name] },
              reminder: @reminders[first.iso8601], remind_on: remind_on(first))
    end

    # Not the title of an event that the family's words hide.
    def label(reasons)
      labels = reasons.reject { |reason| reason.event && !shown?(reason.event) }.map { |reason| reason.label.to_s }
      labels.reject(&:empty?).uniq.join(" and ")
    end

    # Nor, on paper, the title of one that isn't in the calendar.
    def print_label(reasons)
      label(reasons.select { |reason| reason.event.nil? || FieldLookup.calendar_state(reason.event) == :added })
    end

    def shown?(event) = @events.any? { |shown| shown.equal?(event) }

    def who(year_groups) = YearGroups.who(@children, year_groups)

    # Two weeks before, or else the next evening that is before the day itself.
    def remind_on(first)
      date = [first - CARE_DAYS_BEFORE, @evening_over ? @today + 1 : @today].max
      date if date < first
    end
  end
end
