# frozen_string_literal: true

require_relative "../validation_constants"
require_relative "admin_events/merge_handlers"
require_relative "route_helpers"

module SchoolBell
  module AdminEventsHandlers # rubocop:disable Metrics/ModuleLength
    include AdminEventsMergeHandlers
    include RouteHelpers

    private

    def handle_admin_routes(req)
      @demo_mode = false
      req.get("events") do
        @notices = sort_notices_by_date(deps[:repo].list_notices)
        @default_year_groups = deps[:repo].get_default_year_groups
        @dedup_summary = parse_dedup_summary(req.params)
        view("admin/queue")
      end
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

    def handle_admin_settings(req)
      req.is do
        req.get do
          @token_record = deps[:repo].get_oauth_token(current_sub)
          @calendar_id = deps[:config].default_calendar_id
          @timezone = deps[:config].calendar_timezone
          @default_year_groups = deps[:repo].get_default_year_groups
          view("admin/settings")
        end
      end
      req.post "year_groups" do
        deps[:repo].save_default_year_groups(Array(req.params["year_groups"]))
        req.redirect "/settings"
      end
    end

    def handle_admin_notice_action(req, fingerprint)
      req.halt 404, "Notice not found" unless AppHelpers::FINGERPRINT_REGEX.match?(fingerprint)

      notice = deps[:repo].get_notice(fingerprint)
      req.halt 404, "Notice not found" unless notice
      req.halt 404, "Notice not found" if notice[:status] == "merged"

      dispatch_notice_action(req, fingerprint, notice)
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
      deps[:repo].update_notice_sync(notice[:fingerprint], status: "skipped")
      return render_notice_list_htmx if htmx_request?

      req.redirect "/routines"
    end

    def weekday_code_for(date_str)
      date = Date.iso8601(date_str.to_s.strip)
      ValidationConstants::WDAY_TO_WEEKDAY[date.wday]
    rescue Date::Error, TypeError
      nil
    end

    def render_notice_list_htmx(merge_message: nil)
      notices = sort_notices_by_date(deps[:repo].list_notices)
      render("_notice_list", locals: { notices: notices, demo_mode: false, merge_message: merge_message })
    end

    def handle_notice_delete(req, notice)
      req.halt 422, "Only skipped events can be deleted" unless notice[:status] == "skipped"
      req.halt 422, "Remove this event from Google Calendar before deleting it" if calendar_linked?(notice)

      deps[:repo].delete_notice(notice[:fingerprint])
      return "" if htmx_request?

      req.redirect "/events"
    end

    def handle_clear_skipped(req)
      count = deps[:repo].delete_skipped_notices
      msg = if count.positive?
              "Cleared #{count} skipped #{count == 1 ? "event" : "events"}."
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
      updated = pending_fps.empty? ? [] : deps[:repo].bulk_update_notice_sync(pending_fps, status: "skipped")
      updated_by_fp = updated.to_h { |notice| [notice[:fingerprint], notice] }
      notices = notices.map { |notice| updated_by_fp[notice[:fingerprint]] || notice }
      return render("_notice_list", locals: { notices: notices, demo_mode: false }) if htmx_request?

      req.redirect "/events"
    end

    def sync_notice_to_calendar(notice, recreate: false)
      with_calendar_sync(notice) do |sync_service|
        result = sync_service.sync_event(recreate ? notice.merge(cal_event_id: nil) : notice)
        persist_sync_result(notice, result, success_status: "approved") do |fingerprint, updates|
          deps[:repo].update_notice_sync(fingerprint, **updates)
        end
      end
    end

    def respond_notice(req, notice)
      respond_card(req, notice, template: "_notice_card", locals: { notice: notice, demo_mode: false },
                                redirect_to: "/events")
    end
  end
end
