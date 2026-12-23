# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../item_counts"
require_relative "../year_groups"
require_relative "calendar_sync_action"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module AdminRoutinesHandlers
    include CalendarSyncAction
    include RouteParams
    include RouteResponses

    private

    def handle_admin_routines(req)
      @demo_mode = false
      req.is do
        req.get { render_routines_index(req) }
        req.post { handle_create_routine(req) }
      end
      req.on(String) { |fingerprint| handle_admin_routine_action(req, fingerprint) }
    end

    def render_routines_index(req)
      @children = saved_children
      @default_year_groups = Array(deps[:repo].get_default_year_groups)
      @show_all = req.params["all"] == "1"
      all_routines = Array(deps[:repo].list_routines)
      @has_routines = all_routines.any?
      @routines = sort_routines_by_term(
        ItemCounts.filter_by_year_groups(all_routines, default_year_groups: @default_year_groups, show_all: @show_all)
      )
      @newsletters_by_sha = newsletters_by_sha_map
      @guide = load_guide("/routines", routines: all_routines, newsletters: @newsletters_by_sha.values)
      view("admin/routines")
    end

    def handle_create_routine(req)
      attrs = sanitize_routine_params(req.params)
      ensure_routine_weekdays!(req, attrs)
      deps[:repo].create_routine(attrs)
      req.redirect "/routines"
    end

    def handle_admin_routine_action(req, fingerprint)
      halt_unless_valid_fingerprint!(fingerprint, status: 404, message: "Routine not found")

      routine = deps[:repo].get_routine(fingerprint)
      req.halt 404, "Routine not found" unless routine

      dispatch_routine_action(req, fingerprint, routine)
    rescue Store::NotFoundError
      req.halt 404, "Routine not found"
    end

    def dispatch_routine_action(req, fingerprint, routine)
      req.post("edit") do
        attrs = sanitize_routine_params(req.params)
        ensure_routine_weekdays!(req, attrs)
        respond_routine(req, deps[:repo].update_routine_fields(fingerprint, attrs))
      end
      req.post("sync") { respond_routine(req, track_calendar_save(sync_routine_to_calendar(routine))) }
      req.post("skip") { respond_routine(req, deps[:repo].update_routine_sync(fingerprint, status: "skipped")) }
      req.post("restore") { respond_routine(req, deps[:repo].update_routine_sync(fingerprint, status: "pending")) }
      req.post("delete") { handle_delete_routine(req, routine) }
    end

    def handle_delete_routine(req, routine)
      handle_record_delete(req, routine,
                           linked_message: "Remove this routine from Google Calendar before deleting it",
                           redirect_to: "/routines", not_found_message: "Routine not found") do
        deps[:repo].delete_routine(routine[:fingerprint])
      end
    end

    def sync_routine_to_calendar(routine)
      sync_record_to_calendar(routine, sync_method: :sync_routine, success_status: "synced") do |fingerprint, updates|
        deps[:repo].update_routine_sync(fingerprint, **updates)
      end
    end

    def ensure_routine_weekdays!(req, attrs)
      return unless attrs["days_of_week"].empty?

      req.halt 422, "Select at least one weekday for the routine"
    end
  end
end
