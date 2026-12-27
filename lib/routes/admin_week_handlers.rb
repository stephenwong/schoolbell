# frozen_string_literal: true

require_relative "../days_off"
require_relative "../to_dos"
require_relative "../week_handout"
require_relative "../week_plan"
require_relative "admin_events/reminder_handlers"
require_relative "admin_week/care_handlers"
require_relative "route_responses"

module SchoolBell
  # This week (BL-036). Mark done and Undo post to the event's own addresses, which
  # come back here.
  module AdminWeekHandlers
    include AdminWeekCareHandlers
    include RouteResponses

    private

    def handle_admin_week(req)
      @demo_mode = false
      req.is { req.get { render_week(req) } }
      handle_care(req)
    end

    def render_week(req)
      load_week(done: req.params["done"])
      @care_message = care_message(req.params["care"]) unless @care_error
      view("admin/week")
    end

    def load_week(done: nil)
      all_events = deps[:repo].list_notices
      all_routines = deps[:repo].list_routines
      events, hidden_events = split_by_words(all_events)
      routines, hidden_routines = split_by_words(all_routines)
      @out_of_date_count = out_of_date_count(all_events, all_routines)
      @today = Date.today
      family = { year_groups: family_settings.default_year_groups, today: @today }
      days_off = DaysOff.new(rule: no_school_rule(all_events), events: events,
                             reminders: family_settings.care_reminders, **family)
      @week = WeekPlan.new(events: events, routines: routines, days_off: days_off, **family)
      @hidden_count = @week.hidden_count(events: hidden_events, routines: hidden_routines)
      @ticked = ticked_event(events, done)
    end

    # The event Mark done has just ticked, which the address names. An old address
    # can name one that has since been hidden, skipped or put back.
    def ticked_event(events, fingerprint)
      events.find { |event| event[:fingerprint] == fingerprint && ToDos.state(event, today: @today) == :done }
    end
  end
end
