# frozen_string_literal: true

require_relative "../calendar_prompts"
require_relative "../route_params"

module SchoolBell
  # The page that updates every routine whose calendar entry is out of date
  # (BL-037). Update all is the browser pressing each row's own button.
  module AdminRoutinesOutOfDateHandlers
    include CalendarPrompts
    include RouteParams

    OUT_OF_DATE_PAGE = "/routines/out_of_date"
    UP_TO_DATE = "Up to date in your calendar."
    LEFT_ALONE = "This routine has changed. Check it on the Routines page."
    CHECK_AGAIN = "This has changed. Check it and press Update again."

    private

    def handle_out_of_date(req)
      req.is do
        req.get do
          @children = saved_children
          @routines = sort_routines_by_term(out_of_date(deps[:repo].list_routines))
          view("admin/out_of_date")
        end
      end
      req.post(String) { |fingerprint| handle_update_out_of_date(req, fingerprint) }
    end

    def handle_update_out_of_date(req, fingerprint)
      halt_unless_valid_fingerprint!(fingerprint, status: 404, message: "Routine not found")
      routine = deps[:repo].get_routine(fingerprint)
      req.halt 404, "Routine not found" unless routine

      load_family_settings!
      # Its row says why it has to wait, so a button on an older page changes nothing.
      routine = update_out_of_date(req, routine) unless calendar_copy(routine).unsettled_reason
      respond_out_of_date(req, routine)
    rescue Store::NotFoundError
      req.halt 404, "Routine not found"
    end

    # The other parent, or a newsletter, may have changed something since the page
    # was opened. So nothing is saved or sent that this parent hasn't seen.
    def update_out_of_date(req, routine)
      copy = calendar_copy(routine)
      box = only_changed(sanitize_routine_params(req.params), req.params["changed"].to_s).slice("runs_without_school")
      return routine if !copy.in_calendar? || (box.empty? && copy.settled?)

      if copy.version != safe_utf8(req.params["version"])
        @tick_dropped = box.any? && box["runs_without_school"] != (routine[:runs_without_school] == true)
        return routine
      end

      routine = deps[:repo].update_routine_fields(routine[:fingerprint], box) if box.any?
      calendar_copy(routine).settled? ? routine : track_calendar_save(sync_routine_to_calendar(routine))
    end

    # This page has no Getting started card to refresh, so the reply leaves it out.
    def respond_out_of_date(req, routine)
      guide_update("/routines") if @calendar_saved
      return render("_out_of_date_row", locals: out_of_date_row(routine, pressed: true)) if htmx_request?

      req.redirect OUT_OF_DATE_PAGE
    end

    # After a press, a row that is still out of date wasn't sent, or Google refused it.
    def out_of_date_row(routine, pressed: false)
      copy = calendar_copy(routine)
      message = if !copy.in_calendar? then LEFT_ALONE
                elsif routine[:sync_error] || copy.unsettled_reason then nil
                elsif !copy.out_of_date? then @tick_dropped ? LEFT_ALONE : UP_TO_DATE
                elsif pressed then CHECK_AGAIN
                end
      { routine: routine, copy: copy, message: message, children: saved_children, updated: message != LEFT_ALONE }
    end
  end
end
