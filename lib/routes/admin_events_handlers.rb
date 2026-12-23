# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../calendar/deduper"
require_relative "../item_counts"
require_relative "../term_calendar"
require_relative "../validation_constants"
require_relative "admin_events/merge_handlers"
require_relative "admin_events/settings_handlers"
require_relative "calendar_sync_action"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module AdminEventsHandlers # rubocop:disable Metrics/ModuleLength
    include AdminEventsMergeHandlers
    include AdminEventsSettingsHandlers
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
      req.on("settings") { handle_admin_settings(req) }
    end

    def handle_events_index(req)
      @notices = sort_notices_by_date(deps[:repo].list_notices)
      @default_year_groups = deps[:repo].get_default_year_groups
      @show_all = req.params["all"] == "1"
      @children = saved_children
      @newsletters_by_sha = newsletters_by_sha_map
      @guide = load_guide("/events", notices: @notices, newsletters: @newsletters_by_sha.values)
      @dedup_summary = parse_dedup_summary(req.params)
      view("admin/queue")
    end

    def handle_admin_notice_action(req, fingerprint)
      halt_unless_valid_fingerprint!(fingerprint, status: 404, message: "Notice not found")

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
      req.post("approve") { respond_notice(req, track_calendar_save(sync_notice_to_calendar(notice))) }
      req.post("recreate") do
        req.halt 409, "Event is not detached" unless notice[:sync_status] == "detached"

        respond_notice(req, track_calendar_save(sync_notice_to_calendar(notice)))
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
        confidence: notice[:confidence], newsletter_sha256: notice[:newsletter_sha256],
        newsletter_sha256s: Array(notice[:newsletter_sha256s]), needs_review: false
      }
      deps[:repo].upsert_routine(Calendar::Deduper.routine_fingerprint(routine), routine)
      skip_converted_notice(req, notice)
      render_notice_list_or_redirect(req, redirect_to: "/routines")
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

      handle_record_delete(req, notice,
                           linked_message: "Remove this event from Google Calendar before deleting it",
                           redirect_to: "/events", not_found_message: "Notice not found") do
        deps[:repo].delete_notice(notice[:fingerprint])
      end
    end

    def handle_clear_skipped(req)
      show_all = req.params["all"] == "1"
      scoped_skipped = scoped_non_past_notices(deps[:repo].list_notices, status: "skipped", show_all: show_all)
      count = deps[:repo].delete_skipped_notices(fingerprints: scoped_skipped.map { |n| n[:fingerprint] })
      msg = if count.positive?
              "Cleared #{count} skipped #{pluralize(count, "event")}."
            else
              "No skipped events to clear."
            end
      kept = scoped_skipped.count { |n| calendar_linked?(n) }
      msg = "#{msg} Calendar-linked skipped events were kept." if kept.positive?
      render_notice_list_or_redirect(req, redirect_to: events_redirect_path(show_all: show_all), merge_message: msg)
    end

    def handle_skip_remaining(req)
      show_all = req.params["all"] == "1"
      notices = sort_notices_by_date(deps[:repo].list_notices)
      pending_fps = scoped_non_past_notices(notices, status: "pending", show_all: show_all).map { |n| n[:fingerprint] }
      updated = if pending_fps.empty?
                  []
                else
                  deps[:repo].bulk_update_notice_sync(pending_fps, status: "skipped", expected_status: "pending")
                end
      updated_by_fp = updated.to_h { |notice| [notice[:fingerprint], notice] }
      notices = notices.map { |notice| updated_by_fp[notice[:fingerprint]] || notice }
      return render_notice_list_htmx(notices: notices) if htmx_request?

      req.redirect events_redirect_path(show_all: show_all)
    end

    def scoped_non_past_notices(notices, status:, show_all:)
      default_years = Array(deps[:repo].get_default_year_groups)
      ItemCounts.filter_by_year_groups(notices, default_year_groups: default_years, show_all: show_all).select do |n|
        n[:status] == status && !ItemCounts.notice_past?(n)
      end
    end

    def events_redirect_path(show_all:)
      show_all ? "/events?all=1" : "/events"
    end

    def sync_notice_to_calendar(notice)
      sync_record_to_calendar(notice, sync_method: :sync_event, success_status: "approved") do |fingerprint, updates|
        deps[:repo].update_notice_sync(fingerprint, **updates)
      end
    end
  end
end
