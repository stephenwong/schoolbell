# frozen_string_literal: true

require_relative "../to_dos"
require_relative "../week_handout"
require_relative "../week_plan"
require_relative "route_responses"

module SchoolBell
  # This week (BL-036). The page only reads: Mark done and Undo post to the
  # event's own addresses, which come back here.
  module AdminWeekHandlers
    include RouteResponses

    private

    def handle_admin_week(req)
      @demo_mode = false
      req.is { req.get { render_week(req) } }
    end

    def render_week(req)
      all_events = deps[:repo].list_notices
      all_routines = deps[:repo].list_routines
      events, hidden_events = split_by_words(all_events)
      routines, hidden_routines = split_by_words(all_routines)
      @out_of_date_count = out_of_date_count(all_events, all_routines)
      @today = Date.today
      @week = WeekPlan.new(events: events, routines: routines, children: saved_children,
                           year_groups: family_settings.default_year_groups, today: @today)
      @hidden_count = @week.hidden_count(events: hidden_events, routines: hidden_routines)
      @ticked = ticked_event(events, req.params["done"])
      view("admin/week")
    end

    # The event Mark done has just ticked, which the address names. An old address
    # can name one that has since been hidden, skipped or put back.
    def ticked_event(events, fingerprint)
      events.find { |event| event[:fingerprint] == fingerprint && ToDos.state(event, today: @today) == :done }
    end
  end
end
