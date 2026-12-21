# frozen_string_literal: true

module SchoolBell
  module AdminRoutinesHandlers
    VALID_WEEKDAYS = %w[MO TU WE TH FR].freeze
    MAX_EFFECTIVE_LABEL_LENGTH = 80
    DEFAULT_REMINDER_TIME = "07:00"
    FINGERPRINT_REGEX = AppHelpers::FINGERPRINT_REGEX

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
      @default_year_groups = Array(deps[:repo].get_default_year_groups)
      @show_all = req.params["all"] == "1"
      all_routines = Array(deps[:repo].list_routines)
      @routines = filter_routines_for_view(all_routines, @default_year_groups, show_all: @show_all)
      view("admin/routines")
    end

    def handle_create_routine(req)
      attrs = sanitize_routine_params(req.params)
      req.halt 422, "Select at least one weekday for the routine" if attrs["days_of_week"].empty?
      deps[:repo].create_routine(attrs)
      req.redirect "/routines"
    end

    def handle_admin_routine_action(req, fingerprint) # rubocop:disable Metrics/AbcSize
      req.halt 404, "Routine not found" unless FINGERPRINT_REGEX.match?(fingerprint)

      routine = deps[:repo].get_routine(fingerprint)
      req.halt 404, "Routine not found" unless routine

      req.post("edit") do
        attrs = sanitize_routine_params(req.params)
        req.halt 422, "Select at least one weekday for the routine" if attrs["days_of_week"].empty?
        respond_routine(req, deps[:repo].update_routine_fields(fingerprint, attrs))
      end
      req.post("sync") { respond_routine(req, sync_routine_to_calendar(routine)) }
      req.post("skip") { respond_routine(req, deps[:repo].update_routine_sync(fingerprint, status: "skipped")) }
      req.post("restore") { respond_routine(req, deps[:repo].update_routine_sync(fingerprint, status: "pending")) }
      req.post("delete") { handle_delete_routine(req, routine) }
    end

    def handle_delete_routine(req, routine)
      if routine[:cal_event_id].to_s.strip != "" && routine[:sync_status] != "detached"
        req.halt 422, "Remove this routine from Google Calendar before deleting it"
      end
      deps[:repo].delete_routine(routine[:fingerprint])
      return "" if htmx_request?

      req.redirect "/routines"
    rescue ArgumentError => e
      req.halt 422, e.message
    rescue Store::NotFoundError
      req.halt 404, "Routine not found"
    end

    def sync_routine_to_calendar(routine)
      with_calendar_sync(routine) do |sync_service|
        payload = routine[:sync_status] == "detached" ? routine.merge(cal_event_id: nil) : routine
        result = sync_service.sync_routine(payload)
        if result[:sync_status] == "detached"
          deps[:repo].update_routine_sync(routine[:fingerprint], sync_status: "detached")
        else
          deps[:repo].update_routine_sync(
            routine[:fingerprint],
            status: "synced",
            cal_event_id: result[:cal_event_id],
            sync_status: result[:sync_status]
          )
        end
      end
    end

    def respond_routine(req, routine)
      respond_card(req, routine, template: "_routine_card", locals: { routine: routine }, redirect_to: "/routines")
    end

    def filter_routines_for_view(routines, default_year_groups, show_all:)
      return routines if show_all || default_year_groups.empty?

      selected = default_year_groups.map(&:downcase)
      routines.select do |routine|
        groups = Array(routine[:year_groups]).map { |g| g.to_s.downcase }
        groups.empty? || groups.any? { |g| selected.include?(g) || whole_school_label?(g) }
      end
    end

    def sanitize_routine_params(params)
      start_date = valid_iso_date(params["start_date"]) || ""
      end_date = valid_iso_date(params["end_date"])
      end_date = nil if !start_date.empty? && end_date && end_date < start_date

      {
        "title" => clean_notice_text(params["title"], AppHelpers::MAX_TITLE_LENGTH),
        "year_groups" => sanitize_year_groups(params["year_groups"]),
        "days_of_week" => sanitize_days_of_week(params["days_of_week"]),
        "effective_label" => empty_to_nil(clean_notice_text(params["effective_label"], MAX_EFFECTIVE_LABEL_LENGTH)),
        "start_date" => start_date,
        "end_date" => end_date,
        "reminder_time" => valid_time(params["reminder_time"]) || DEFAULT_REMINDER_TIME
      }
    end

    def sanitize_days_of_week(raw)
      Array(raw).map { |day| safe_utf8(day).strip.upcase }
                .select { |day| VALID_WEEKDAYS.include?(day) }
                .uniq
    end
  end
end
