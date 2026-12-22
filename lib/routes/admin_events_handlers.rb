# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../term_calendar"
require_relative "../validation_constants"
require_relative "admin_events/merge_handlers"
require_relative "calendar_sync_action"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module AdminEventsHandlers # rubocop:disable Metrics/ModuleLength
    include AdminEventsMergeHandlers
    include CalendarSyncAction
    include RouteParams
    include RouteResponses

    private

    def handle_admin_routes(req)
      @demo_mode = false
      req.get("events") { handle_events_index(req) }
      req.on "notices" do
        req.post("skip_remaining") { handle_skip_remaining(req) }
        req.post("deduplicate") { handle_deduplicate(req) }
        req.post("merge_batch") { handle_merge_batch(req) }
        req.post("clear_skipped") { handle_clear_skipped(req) }
        req.on(String) { |fingerprint| handle_admin_notice_action(req, fingerprint) }
      end
      req.on("newsletters") { handle_admin_sources(req) }
      req.on("settings") { handle_admin_settings(req) }
    end

    def handle_events_index(req)
      @notices = sort_notices_by_date(deps[:repo].list_notices)
      @default_year_groups = deps[:repo].get_default_year_groups
      @show_all = req.params["all"] == "1"
      @children = deps[:repo].get_children || []
      @dedup_summary = parse_dedup_summary(req.params)
      view("admin/queue")
    end

    def handle_admin_settings(req)
      req.is do
        req.get do
          assign_settings_state
          @children = deps[:repo].get_children || []
          view("admin/settings")
        end
      end
      req.post "children" do
        children = sanitize_children_params(req.params["children"])
        if distinct_child_count(children) > ValidationConstants::MAX_CHILDREN
          assign_settings_state
          @children = children
          @error = "You can save up to #{ValidationConstants::MAX_CHILDREN} children. " \
                   "Please remove the extra children and try again."
          response.status = 422
          view("admin/settings")
        else
          deps[:repo].save_children(children)
          req.redirect "/settings"
        end
      end
    end

    def assign_settings_state
      @token_record = deps[:repo].get_oauth_token(current_sub)
      @calendar_id = deps[:config].default_calendar_id
      @timezone = deps[:config].calendar_timezone
    end

    def distinct_child_count(children)
      children.uniq { |child| [child[:name], child[:year_group]] }.size
    end

    def handle_admin_notice_action(req, fingerprint)
      req.halt 404, "Notice not found" unless AppHelpers::FINGERPRINT_REGEX.match?(fingerprint)

      notice = deps[:repo].get_notice(fingerprint)
      req.halt 404, "Notice not found" unless notice
      req.halt 404, "Notice not found" if notice[:status] == "merged"

      dispatch_notice_action(req, fingerprint, notice)
    rescue Store::NotFoundError
      req.halt 404, "Notice not found"
    end

    def dispatch_notice_action(req, fingerprint, notice) # rubocop:disable Metrics/AbcSize
      req.post("edit") do
        respond_notice(req, deps[:repo].update_notice_fields(fingerprint, sanitize_notice_params(req.params)))
      end
      req.post("approve") { respond_notice(req, sync_notice_to_calendar(notice, recreate: false)) }
      req.post("recreate") do
        req.halt 409, "Event is not detached" unless notice[:sync_status] == "detached"

        respond_notice(req, sync_notice_to_calendar(notice, recreate: true))
      end
      req.post("skip") { respond_notice(req, deps[:repo].update_notice_sync(fingerprint, status: "skipped")) }
      req.post("restore") { respond_notice(req, deps[:repo].update_notice_sync(fingerprint, status: "pending")) }
      req.post("merge") { handle_notice_merge(req, notice) }
      req.post("delete") { handle_notice_delete(req, notice) }
      req.post("convert_to_routine") { handle_convert_to_routine(req, notice) }
    end

    def handle_convert_to_routine(req, notice)
      if calendar_linked?(notice)
        req.halt 422, "Remove this event from Google Calendar before converting it to a routine"
      end
      day_code = weekday_code_for(notice[:start_date])
      req.halt 422, "Event needs a weekday start date to convert to a routine" unless day_code

      routine = {
        title: notice[:title], year_groups: Array(notice[:year_groups]), days_of_week: [day_code],
        start_date: notice[:start_date], source: "extracted", source_quote: notice[:source_quote],
        confidence: notice[:confidence], newsletter_sha256: notice[:newsletter_sha256], needs_review: false
      }
      deps[:repo].upsert_routine(Calendar::DuplicateMatcher.routine_fingerprint(routine), routine)
      skip_converted_notice(req, notice)
      return render_notice_list_htmx if htmx_request?

      req.redirect "/routines"
    end

    # Second convert write (#67): the routine is already saved, so a vanished
    # notice is a logged 404 (retry-safe) while transient errors still 500.
    def skip_converted_notice(req, notice)
      deps[:repo].update_notice_sync(notice[:fingerprint], status: "skipped")
    rescue Store::NotFoundError => e
      deps[:logger].warn(
        event: "convert_to_routine_notice_not_found",
        message: e.message,
        error_class: e.class.name,
        fingerprint: notice[:fingerprint],
        routine_saved: true
      )
      req.halt 404, "Notice not found"
    end

    def weekday_code_for(date_str)
      date = TermCalendar.parse_iso_date(date_str)
      ValidationConstants::WDAY_TO_WEEKDAY[date&.wday]
    rescue TypeError
      nil
    end

    def handle_notice_delete(req, notice)
      req.halt 422, "Only skipped events can be deleted" unless notice[:status] == "skipped"
      req.halt 422, "Remove this event from Google Calendar before deleting it" if calendar_linked?(notice)

      deps[:repo].delete_notice(notice[:fingerprint])
      return "" if htmx_request?

      req.redirect "/events"
    rescue ArgumentError => e
      req.halt 422, e.message
    rescue Store::NotFoundError
      req.halt 404, "Notice not found"
    end

    def handle_clear_skipped(req)
      count = deps[:repo].delete_skipped_notices
      msg = if count.positive?
              "Cleared #{count} skipped #{pluralize(count, "event")}."
            else
              "No skipped events to clear."
            end
      kept = deps[:repo].list_notices.count do |n|
        n[:status] == "skipped" && calendar_linked?(n)
      end
      msg = "#{msg} Calendar-linked skipped events were kept." if kept.positive?
      return render_notice_list_htmx(merge_message: msg) if htmx_request?

      req.redirect "/events"
    end

    def handle_skip_remaining(req)
      notices = sort_notices_by_date(deps[:repo].list_notices)
      pending_fps = notices.select { |n| n[:status] == "pending" }.map { |n| n[:fingerprint] }
      updated = if pending_fps.empty?
                  []
                else
                  deps[:repo].bulk_update_notice_sync(pending_fps, status: "skipped", expected_status: "pending")
                end
      updated_by_fp = updated.to_h { |notice| [notice[:fingerprint], notice] }
      notices = notices.map { |notice| updated_by_fp[notice[:fingerprint]] || notice }
      if htmx_request?
        return render("_notice_list", locals: { notices: notices, demo_mode: false,
                                                children: deps[:repo].get_children || [] })
      end

      req.redirect "/events"
    end

    def sync_notice_to_calendar(notice, recreate: false)
      with_calendar_sync(notice) do |sync_service|
        payload = if recreate || notice[:sync_status] == "detached"
                    notice.merge(cal_event_id: nil)
                  else
                    notice
                  end
        result = sync_service.sync_event(with_matching_children(payload))
        persist_sync_result(notice, result, success_status: "approved") do |fingerprint, updates|
          deps[:repo].update_notice_sync(fingerprint, **updates)
        end
      end
    end
  end
end
