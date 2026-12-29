# frozen_string_literal: true

require_relative "../routine_days"
require_relative "../routine_words"
require_relative "../validation_constants"
require_relative "../view_helpers"

module SchoolBell
  class CalendarCopy
    # Says what an update would change in Google Calendar.
    module Wording
      # More days than this for one reason are given as a range.
      LISTED_DAYS = 3

      def changes
        [*(timetable_changes if resets_single_days?), (evening_change if evening_differs?),
         skip_change("Will skip", newly_skipped), skip_change("Will remind you again on", back_on)].compact
      end

      def schedule = "#{how_often} · #{clock_time}"

      private

      def newly_skipped = skips.dates.select { |date| date >= today } - sent_dates

      # Not a day off that no longer fits in what is sent.
      def back_on = (sent_dates - skips.upcoming).select { |date| skips.falls_on?(date) }

      def timetable_changes
        days = RoutineDays.new(routine)
        moved = pattern_differs? && days.week && RoutineDays.new(saved || {}).week
        new_days = "New days: #{sentence(RoutineWords::DAY_NAMES.values_at(*days.weekdays))}"
        # A new pattern names its days, unless only its week moved.
        words = [moved || !pattern_differs? ? new_days : nil, date_change("first day", :start_date),
                 date_change("end date", :end_date), "New time: #{clock_time}"]
        # Nothing else is known about a routine added before copies were saved.
        changed = words.zip(timetable(routine), timetable(saved || routine))
                       .filter_map { |text, now, before| text if now != before }
        return changed unless pattern_differs?

        moved ? [*changed, "Now on the other week"] : ["Now #{how_often_now(days)}", *changed]
      end

      def how_often = RoutineWords.schedule(routine) { |names| sentence(names) }.to_s

      def how_often_now(days)
        words = how_often.sub(/\A./, &:downcase)
        days.monthly? && days.settled? ? "the #{words}" : words
      end

      def evening_change
        time = evening_of(routine)
        return "No evening reminder" if time == ValidationConstants::NO_EVENING_REMINDER

        "New evening reminder: #{clock.format_clock_time(time)}"
      end

      def clock_time = clock.format_clock_time(time_of(routine))

      def date_change(name, field)
        iso = routine[field].to_s
        iso.empty? ? "No #{name}" : "New #{name}: #{day(Date.iso8601(iso))}"
      end

      def skip_change(lead, dates)
        return if dates.empty?

        groups = dates.group_by { |date| reason_for(date) }
        holidays = groups.delete(:holidays)
        public_holidays = groups.delete(:public_holidays)
        phrases = groups.values.flat_map { |days| days_off_phrases(days) }
        phrases += public_holiday_phrases(public_holidays) if public_holidays
        phrases << "the school holidays" if holidays
        "#{lead} #{sentence(phrases)}"
      end

      # A parent's own reason first, and nil when there is school after all.
      def reason_for(date)
        reasons = rule.reasons_on(date)
        reasons.find(&:from_parent?) || (:holidays if reasons.any? { |reason| reason.kind == :holidays }) ||
          (:public_holidays if reasons.any?)
      end

      def days_off_phrases(days)
        return days.map { |date| day(date) } if days.size <= LISTED_DAYS

        ["#{days.size} days from #{day(days.first)} to #{day(days.last)}"]
      end

      def public_holiday_phrases(days)
        days.size <= LISTED_DAYS ? days.map { |date| day(date) } : ["#{days.size} public holidays"]
      end

      def day(date) = clock.format_day(date, today: today)

      def sentence(phrases)
        *others, last = phrases
        others.empty? ? last : "#{others.join(", ")} and #{last}"
      end

      def clock = @clock ||= Object.new.extend(ViewHelpers)
    end
  end
end
