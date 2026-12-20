# frozen_string_literal: true

module SchoolBell
  module AdminEventsHandlers # rubocop:disable Metrics/ModuleLength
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

      dispatch_notice_action(req, fingerprint, notice)
    end

    def dispatch_notice_action(req, fingerprint, notice)
      req.post("edit") do
        respond_notice(req, deps[:repo].update_notice_fields(fingerprint, sanitize_notice_params(req.params)))
      end
      req.post("approve") { respond_notice(req, sync_notice_to_calendar(notice, recreate: false)) }
      req.post("recreate") { respond_notice(req, sync_notice_to_calendar(notice, recreate: true)) }
      req.post("skip") { respond_notice(req, deps[:repo].update_notice_sync(fingerprint, status: "skipped")) }
      req.post("restore") { respond_notice(req, deps[:repo].update_notice_sync(fingerprint, status: "pending")) }
      req.post("merge") { handle_notice_merge(req, notice) }
      req.post("delete") { handle_notice_delete(req, notice) }
      req.post("convert_to_routine") { handle_convert_to_routine(req, notice) }
    end

    def handle_convert_to_routine(req, notice)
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
      { 1 => "MO", 2 => "TU", 3 => "WE", 4 => "TH", 5 => "FR" }[date.wday]
    rescue Date::Error, TypeError
      nil
    end

    def render_notice_list_htmx(merge_message: nil)
      notices = sort_notices_by_date(deps[:repo].list_notices)
      render("_notice_list", locals: { notices: notices, demo_mode: false, merge_message: merge_message })
    end

    def handle_notice_merge(req, notice)
      target_fp = notice[:possible_duplicate_of].to_s
      req.halt 422, "No merge target" unless AppHelpers::FINGERPRINT_REGEX.match?(target_fp)

      merged_target = deps[:repo].merge_notice_into(notice[:fingerprint], target_fp)
      target_title = merged_target&.dig(:title) || notice[:possible_duplicate_title] || "existing event"
      return render_notice_list_htmx(merge_message: "Merged duplicate into #{target_title}.") if htmx_request?

      req.redirect "/events"
    rescue Store::NotFoundError
      req.halt 404, "Target notice not found"
    end

    def handle_merge_batch(req)
      target_fp = req.params["target_fingerprint"].to_s.strip
      req.halt 422, "Invalid merge target" unless AppHelpers::FINGERPRINT_REGEX.match?(target_fp)

      sources = parse_merge_sources(req.params["source_fingerprints"], target_fp)
      req.halt 422, "Select at least one other event to merge" if sources.empty?
      req.halt 422, "Too many events selected (max 10)" if sources.size > 10

      merged_target = deps[:repo].merge_notices_batch(
        sources, target_fp, field_overrides: extract_merge_overrides(req.params)
      )
      target_title = merged_target&.dig(:title) || "existing event"
      msg = "Merged #{sources.size} #{sources.size == 1 ? "event" : "events"} into #{target_title}."
      return render_notice_list_htmx(merge_message: msg) if htmx_request?

      req.redirect "/events"
    rescue Store::NotFoundError
      req.halt 404, "Target notice not found"
    end

    def parse_merge_sources(raw_sources, target_fp)
      Array(raw_sources).map { |fp| fp.to_s.strip }.grep(AppHelpers::FINGERPRINT_REGEX).uniq.reject { |fp| fp == target_fp }
    end

    def extract_merge_overrides(params)
      override_keys = %w[title start_date end_date start_time end_time all_day location year_groups]
      present = params.slice(*override_keys)
      return {} if present.empty?

      sanitize_notice_params(present).transform_keys(&:to_sym).slice(*present.keys.map(&:to_sym))
    end

    def handle_notice_delete(req, notice)
      req.halt 422, "Only skipped events can be deleted" unless notice[:status] == "skipped"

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
      return render_notice_list_htmx(merge_message: msg) if htmx_request?

      req.redirect "/events"
    end

    def handle_deduplicate(req)
      result = deps[:notice_deduplicator].run
      query = "dedup_merged=#{result[:merged].to_i}" \
              "&dedup_routines=#{result[:routine_overlaps].to_i}" \
              "&dedup_flagged=#{result[:flagged].to_i}"
      req.redirect "/events?#{query}"
    end

    def parse_dedup_summary(params)
      keys = %w[dedup_merged dedup_routines dedup_flagged]
      return nil unless keys.any? { |k| params.key?(k) }

      merged = bound_dedup_count(params["dedup_merged"])
      routines = bound_dedup_count(params["dedup_routines"])
      flagged = bound_dedup_count(params["dedup_flagged"])
      format_dedup_summary(merged: merged, routines: routines, flagged: flagged)
    end

    def bound_dedup_count(raw)
      raw.to_s.match?(/\A\d{1,4}\z/) ? raw.to_i : 0
    end

    def format_dedup_summary(merged:, routines:, flagged:)
      parts = []
      parts << "Merged #{merged} duplicate #{merged == 1 ? "event" : "events"}" if merged.positive?
      parts << "#{routines} routine #{routines == 1 ? "overlap" : "overlaps"} skipped" if routines.positive?
      parts << "#{flagged} flagged to review" if flagged.positive?
      parts.empty? ? "No duplicate events found." : "#{parts.join(", ")}."
    end

    def handle_skip_remaining(req)
      notices = sort_notices_by_date(deps[:repo].list_notices).map do |notice|
        if notice[:status] == "pending"
          deps[:repo].update_notice_sync(notice[:fingerprint], status: "skipped")
        else
          notice
        end
      end
      return render("_notice_list", locals: { notices: notices, demo_mode: false }) if htmx_request?

      req.redirect "/events"
    end

    def sync_notice_to_calendar(notice, recreate: false)
      with_calendar_sync(notice) do |sync_service|
        result = sync_service.sync_event(recreate ? notice.merge(cal_event_id: nil) : notice)
        if result[:sync_status] == "detached"
          deps[:repo].update_notice_sync(notice[:fingerprint], sync_status: "detached")
        else
          deps[:repo].update_notice_sync(
            notice[:fingerprint], status: "approved",
                                  cal_event_id: result[:cal_event_id], sync_status: result[:sync_status]
          )
        end
      end
    end

    def with_calendar_sync(record)
      yield build_sync_service_for(current_sub)
    rescue Calendar::InvalidEventError => e
      calendar_sync_error(record, 422, e.message)
    rescue Auth::InvalidGrantError, Auth::InsufficientScopeError
      calendar_sync_error(record, 401, "Google Calendar authorization expired. Please reconnect.")
    rescue Calendar::SyncError => e
      deps[:logger].warn(event: "calendar_sync_failed", message: e.message, error_class: e.class.name)
      calendar_sync_error(record, 502, "Could not sync to Google Calendar. Please try again.")
    end

    def calendar_sync_error(notice, status, message)
      response.status = status
      notice.merge(sync_error: message, sync_reconsent: status == 401)
    end

    def respond_card(req, record, template:, locals:, redirect_to:)
      return render(template, locals: locals) if htmx_request?
      return req.redirect "/auth/login?reconsent=1" if record[:sync_reconsent]

      req.redirect redirect_to
    end

    def respond_notice(req, notice)
      respond_card(req, notice, template: "_notice_card", locals: { notice: notice, demo_mode: false },
                                redirect_to: "/events")
    end
  end
end
