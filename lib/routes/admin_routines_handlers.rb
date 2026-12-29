# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../item_counts"
require_relative "../year_groups"
require_relative "admin_routines/out_of_date_handlers"
require_relative "calendar_removal"
require_relative "route_responses"
require_relative "routine_form"

module SchoolBell
  module AdminRoutinesHandlers
    include AdminRoutinesOutOfDateHandlers
    include CalendarRemoval
    include RouteResponses
    include RoutineForm

    private

    def handle_admin_routines(req)
      @demo_mode = false
      req.is do
        req.get { render_routines_index(req) }
        req.post { handle_create_routine(req) }
      end
      req.on("out_of_date") { handle_out_of_date(req) }
      req.on(String) { |fingerprint| handle_admin_routine_action(req, fingerprint) }
    end

    def render_routines_index(req)
      @children = saved_children
      @default_year_groups = family_settings.default_year_groups
      @show_all = req.params["all"] == "1"
      all_routines = Array(deps[:repo].list_routines)
      assign_shown_routines(all_routines)
      @newsletters_by_sha = newsletters_by_sha_map
      notices = deps[:repo].list_notices
      @out_of_date_count = out_of_date_count(notices, all_routines)
      @guide = load_guide("/routines", notices: notices, routines: all_routines,
                                       newsletters: @newsletters_by_sha.values)
      view("admin/routines")
    end

    def assign_shown_routines(all_routines)
      shown, hidden = split_by_words(all_routines)
      @has_routines = shown.any?
      @any_hidden = hidden.any?
      @hidden_count = ItemCounts.countable_hidden_routines(hidden, default_year_groups: @default_year_groups).size
      @routines = sort_routines_by_term(
        ItemCounts.filter_by_year_groups(shown, default_year_groups: @default_year_groups, show_all: @show_all)
      )
    end

    def handle_create_routine(req)
      attrs = routine_from_form(req)
      load_family_settings!
      routine = deps[:repo].create_routine(attrs)
      show_all = req.params["all"] == "1" || ItemCounts.other_years?(routine, family_settings.default_year_groups)
      req.redirect(show_all ? "/routines?all=1" : "/routines")
    end

    def handle_admin_routine_action(req, fingerprint)
      halt_unless_valid_fingerprint!(fingerprint, status: 404, message: "Routine not found")

      routine = deps[:repo].get_routine(fingerprint)
      req.halt 404, "Routine not found" unless routine

      load_family_settings!
      dispatch_routine_action(req, fingerprint, routine)
    rescue Store::NotFoundError
      req.halt 404, "Routine not found"
    end

    def dispatch_routine_action(req, fingerprint, routine)
      req.post("edit") do
        edits = routine_edits(req, routine)
        respond_routine(req, deps[:repo].update_routine_fields(fingerprint, edits,
                                                               filled_in: dates_filled_in(req, edits)))
      end
      req.post("week") { respond_routine(req, choose_week(req, routine)) }
      req.post("sync") { respond_routine(req, track_calendar_save(sync_routine_to_calendar(routine))) }
      req.post("skip") { respond_routine(req, skip_item(:routine, routine)) }
      req.post("calendar_remove") { respond_routine(req, remove_from_calendar(:routine, routine)) }
      req.post("restore") { respond_routine(req, deps[:repo].bring_back_routine(fingerprint)) }
      req.post("delete") { handle_delete_routine(req, routine) }
    end

    # Changes nothing if the page showed another week than the saved one, because the
    # other parent has answered since it was opened.
    def choose_week(req, routine)
      week = week_chosen(req, routine)
      week ? deps[:repo].update_routine_fields(routine[:fingerprint], week) : routine
    end

    def handle_delete_routine(req, routine)
      handle_record_delete(req, routine, linked_message: linked_refusal(:routine, routine),
                                         redirect_to: "/routines", not_found_message: "Routine not found") do
        deps[:repo].delete_routine(routine[:fingerprint])
      end
    end

    # The days to skip are worked out first, so that Google isn't called when they
    # can't be: sending none would bring every skipped day back.
    def sync_routine_to_calendar(routine)
      skips = no_school_rule.skips_for(routine)
      routine = routine.merge(skip_dates: skips.dates.map(&:iso8601), covered_until: skips.covered_until.iso8601)
      sync_record_to_calendar(routine, sync_method: :sync_routine, success_status: "synced") do |fingerprint, updates|
        deps[:repo].update_routine_sync(fingerprint, **updates, sent: routine)
      rescue Store::NotFoundError
        raise unless updates[:cal_event_id]

        copy = Store::RoutineStore.calendar_copy(routine)
        deps[:repo].upsert_routine(fingerprint, routine.merge(updates, needs_review: false, calendar_copy: copy))
      end
    end
  end
end
