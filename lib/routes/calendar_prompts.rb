# frozen_string_literal: true

require_relative "../calendar_copy"
require_relative "../fortnight_choice"
require_relative "../no_school"
require_relative "../routine_days"
require_relative "request_records"

module SchoolBell
  # Says which routines are out of date in Google Calendar (BL-037): the mark on
  # a card, and the prompt with the number of them.
  module CalendarPrompts
    include RequestRecords

    private

    def calendar_copy(routine) = CalendarCopy.new(routine, no_school_rule)

    # The family's words never hide a routine that is in the calendar, so there is
    # nothing to leave out here.
    def out_of_date(routines) = routines.select { |routine| calendar_copy(routine).out_of_date? }

    def out_of_date_count(notices, routines)
      no_school_rule(notices)
      out_of_date(routines).size
    end

    # The change has been saved by now, so a failed read just leaves the mark out.
    def card_out_of_date?(routine)
      htmx_request? && calendar_copy(routine).out_of_date?
    rescue StandardError => e
      deps[:logger].warn(event: "card_out_of_date_failed", message: e.message, error_class: e.class.name)
      false
    end

    # Which of its two weeks a fortnightly routine is on. Nil for any other routine.
    def fortnight_choice(routine)
      FortnightChoice.new(routine, no_school_rule) if RoutineDays.new(routine).fortnightly?
    end

    # As above, a failed read just leaves the dates out.
    def card_fortnight_choice(routine)
      fortnight_choice(routine) if htmx_request?
    rescue StandardError => e
      deps[:logger].warn(event: "card_fortnight_failed", message: e.message, error_class: e.class.name)
      nil
    end

    # The new prompt to send beside events whose days off count, or did. Pass each
    # one as it was before the change and as it is now.
    def calendar_prompt_update(*events)
      return "" unless htmx_request? && events.compact.any? { |event| NoSchool.counts?(event) }

      count = out_of_date_count(*lists_after_saving.values_at(:notices, :routines))
      render("_calendar_prompt", locals: { count: count, oob: true })
    rescue StandardError => e
      deps[:logger].warn(event: "calendar_prompt_failed", message: e.message, error_class: e.class.name)
      ""
    end
  end
end
