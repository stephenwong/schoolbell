# frozen_string_literal: true

require "date"
require "digest"
require_relative "calendar/errors"
require_relative "calendar_copy/wording"
require_relative "field_lookup"
require_relative "no_school"
require_relative "routine_days"
require_relative "validation_constants"

module SchoolBell
  # Whether Google Calendar still has what a routine says now (BL-037). `rule` is
  # the NoSchool rule. The copy of what was sent is saved only once Google takes it,
  # so a failed update stays out of date.
  class CalendarCopy
    include Wording

    MONTHS_AHEAD = 12

    attr_reader :routine, :rule, :skips, :today

    def initialize(routine, rule, today: Date.today)
      @routine = routine
      @rule = rule
      @today = today
      @skips = rule.skips_for(routine, today: today)
    end

    def in_calendar?
      routine[:status] == "synced" && FieldLookup.calendar_linked?(routine)
    end

    # A routine added before copies were saved only asks if it has days to skip, or if
    # it isn't weekly with the usual evening reminder, as it was when it was added.
    def out_of_date?
      return false unless in_calendar?
      return true if reschedules? || evening_differs?
      return skips.upcoming.any? unless saved

      skips_differ? || more_days_soon?
    end

    # In the calendar, and known to be the same there.
    def settled? = in_calendar? && !saved.nil? && !out_of_date?

    # Why it can't be sent yet, for a routine whose week isn't known (BL-008).
    def unsettled_reason
      days = RoutineDays.new(routine)
      Calendar::UnsettledError.new(days.repeats).message unless days.settled?
    end

    # Google puts single days that were changed by hand back to normal for these,
    # but not for new skipped days (tested on 2026-12-27).
    def resets_single_days? = reschedules?

    # Changes whenever the row on the update page would say something else.
    def version
      Digest::SHA256.hexdigest([*timetable(routine), *pattern_of(routine), evening_of(routine),
                                *skips.upcoming.map(&:iso8601)].join("|"))
    end

    private

    def saved = routine[:calendar_copy]

    def reschedules? = pattern_differs? || (!saved.nil? && timetable(routine) != timetable(saved))

    def pattern_differs? = pattern_of(routine) != pattern_of(saved || {})

    def pattern_of(record) = RoutineDays.new(record).pattern

    # Not part of the timetable, because Google leaves single days alone for this
    # (tested on 2026-12-27).
    def evening_differs? = evening_of(routine) != evening_of(saved || {})

    def evening_of(record)
      time = record[:evening_time].to_s
      time.empty? ? ValidationConstants::DEFAULT_EVENING_TIME : time
    end

    def timetable(record)
      [Array(record[:days_of_week]).sort.join(","), record[:start_date].to_s, record[:end_date].to_s, time_of(record)]
    end

    def time_of(record)
      time = record[:reminder_time].to_s
      time.empty? ? ValidationConstants::DEFAULT_REMINDER_TIME : time
    end

    def covered_until = Date.iso8601(saved[:covered_until])

    # From today on, because old events are deleted and take their days off along.
    def sent_dates
      @sent_dates ||= Array(saved && saved[:skip_dates]).map { |iso| Date.iso8601(iso) }.select { |date| date >= today }
    end

    def skips_differ?
      skips.upcoming.select { |date| date <= covered_until } != sent_dates.sort
    end

    # Days that didn't fit in Google's list, or a year added to the term table. They
    # ask once, in good time, and not every week.
    def more_days_soon?
      skips.upcoming.any? { |date| date > covered_until && date <= (today >> MONTHS_AHEAD) }
    end
  end
end
