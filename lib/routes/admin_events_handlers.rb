# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../item_counts"
require_relative "../no_school"
require_relative "admin_events/bulk_handlers"
require_relative "admin_events/convert_handlers"
require_relative "admin_events/merge_handlers"
require_relative "admin_events/reminder_handlers"
require_relative "calendar_removal"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module AdminEventsHandlers
    include AdminEventsBulkHandlers
    include AdminEventsConvertHandlers
    include AdminEventsMergeHandlers
    include AdminEventsReminderHandlers
    include CalendarRemoval
    include RouteParams
    include RouteResponses

    private

    def handle_admin_events(req)
      @demo_mode = false
      req.get("events") { handle_events_index(req) }
      req.on "notices" do
        req.post("skip_remaining") { handle_skip_remaining(req) }
        req.post("skip_selected") { handle_skip_selected(req) }
        req.post("restore_selected") { handle_restore_selected(req) }
        req.post("deduplicate") { handle_deduplicate(req) }
        req.post("merge_batch") { handle_merge_batch(req) }
        req.post("clear_skipped") { handle_clear_skipped(req) }
        req.on(String) { |fingerprint| handle_admin_notice_action(req, fingerprint) }
      end
    end

    def handle_events_index(req)
      all_notices = sort_notices_by_date(deps[:repo].list_notices)
      @default_year_groups = family_settings.default_year_groups
      @notices, hidden = split_by_words(all_notices)
      @any_hidden = hidden.any?
      @hidden_count = ItemCounts.countable_hidden_notices(hidden, default_year_groups: @default_year_groups).size
      @show_all = req.params["all"] == "1"
      @children = saved_children
      @newsletters_by_sha = newsletters_by_sha_map
      routines = deps[:repo].list_routines
      @out_of_date_count = out_of_date_count(all_notices, routines)
      @guide = load_guide("/events", notices: all_notices, routines: routines,
                                     newsletters: @newsletters_by_sha.values)
      @dedup_summary = parse_dedup_summary(req.params)
      view("admin/events")
    end

    def handle_admin_notice_action(req, fingerprint)
      halt_unless_valid_fingerprint!(fingerprint, status: 404, message: "Notice not found")

      notice = deps[:repo].get_notice(fingerprint)
      req.halt 404, "Notice not found" unless notice
      req.halt 404, "Notice not found" if notice[:status] == "merged"

      load_family_settings!
      @notice_before = notice
      dispatch_notice_action(req, fingerprint, notice)
    rescue Store::NotFoundError
      req.halt 404, "Notice not found"
    end

    def dispatch_notice_action(req, fingerprint, notice) # rubocop:disable Metrics/AbcSize
      req.post("edit") do
        attrs = sanitize_notice_params(req.params)
        ensure_title!(req, attrs)
        ensure_dates!(req)
        attrs, changed = link_action(attrs, req.params["changed"])
        attrs = only_changed(attrs, changed)
        respond_notice(req, deps[:repo].update_notice_fields(fingerprint, attrs))
      end
      req.post("approve") { respond_notice(req, track_calendar_save(sync_notice_to_calendar(notice))) }
      req.post("recreate") do
        req.halt 409, "Event is not detached" unless notice[:sync_status] == "detached"

        respond_notice(req, track_calendar_save(sync_notice_to_calendar(notice)))
      end
      req.post("use_idea") { handle_use_idea(req, fingerprint, notice) }
      dispatch_to_do_action(req, fingerprint, notice)
      req.post("there_is_school") { handle_there_is_school(req, fingerprint, notice) }
      req.post("skip") { respond_notice(req, skip_item(:event, notice)) }
      req.post("calendar_remove") { respond_notice(req, remove_from_calendar(:event, notice)) }
      req.post("restore") { handle_restore(req, fingerprint) }
      req.post("merge") { handle_notice_merge(req, notice) }
      req.post("delete") { handle_notice_delete(req, notice) }
      req.post("convert_to_routine") { handle_convert_to_routine(req, notice) }
    end

    def handle_restore(req, fingerprint)
      notice = deps[:repo].bring_back_notice(fingerprint)
      # The other parent merged it while this was being saved.
      req.halt 404, "Notice not found" if notice[:status] == "merged"

      respond_notice(req, notice)
    end

    # The other parent may have answered since the page was opened. Theirs stays.
    def handle_there_is_school(req, fingerprint, notice)
      notice = deps[:repo].update_notice_fields(fingerprint, no_school: false) if notice[:no_school].nil?
      respond_notice(req, notice)
    end

    # A scan may have stated what to bring since the page was opened. The card
    # then shows that, with a message.
    def handle_use_idea(req, fingerprint, notice)
      saved = deps[:repo].use_notice_prep_idea(fingerprint)
      message = "Now press Update Calendar to add it there." if PrepDetails.calendar_update?(saved)
      respond_notice(req, saved, prep_message: message)
    rescue Store::NotFoundError
      raise
    rescue ArgumentError => e
      # Read again, because the note that refused it may be newer than `notice`.
      respond_notice(req, deps[:repo].get_notice(fingerprint) || notice, prep_message: e.message)
    end

    def handle_notice_delete(req, notice)
      req.halt 422, "Only skipped events can be deleted" unless notice[:status] == "skipped"

      if FieldLookup.reminder?(notice) && !calendar_linked?(notice)
        req.halt 422, "Remove this event's reminder from Google Calendar before deleting it"
      end

      handle_record_delete(req, notice, linked_message: linked_refusal(:event, notice),
                                        redirect_to: "/events", not_found_message: "Notice not found") do
        deps[:repo].delete_notice(notice[:fingerprint])
      end
    end

    def handle_clear_skipped(req)
      show_all = req.params["all"] == "1"
      notices = visible_notices
      scoped_skipped = scoped_non_past_notices(notices, status: "skipped", show_all: show_all)
      count = deps[:repo].delete_skipped_notices(fingerprints: scoped_skipped.map { |n| n[:fingerprint] })
      msg = if count.positive?
              "Cleared #{count} skipped #{pluralize(count, "event")}."
            else
              "No skipped events to clear."
            end
      # The page names only the events it asked to delete, not the ones it leaves.
      in_scope = scoped_non_past_notices(notices, status: "skipped", show_all: show_all, shown: nil)
      kept = in_scope.count { |n| calendar_linked?(n) }
      msg = "#{msg} Calendar-linked skipped events were kept." if kept.positive?
      msg = "#{msg} Skipped events with a reminder were kept." if in_scope.any? { |n| FieldLookup.reminder?(n) }
      render_notice_list_or_redirect(req, redirect_to: events_redirect_path(show_all: show_all), merge_message: msg)
    end

    def handle_skip_remaining(req)
      show_all = req.params["all"] == "1"
      notices = sort_notices_by_date(visible_notices)
      pending_fps = scoped_non_past_notices(notices, status: "pending", show_all: show_all).map { |n| n[:fingerprint] }
      wanted = notices.select { |notice| pending_fps.include?(notice[:fingerprint]) }
      updated = if pending_fps.empty?
                  []
                else
                  deps[:repo].bulk_update_notice_sync(pending_fps, status: "skipped", expected_status: "pending")
                end
      render_notice_list_or_redirect(req, redirect_to: events_redirect_path(show_all: show_all),
                                          notices: with_saved(notices, wanted, updated),
                                          changed: wanted + updated,
                                          merge_message: [kept_for_reminders(show_all),
                                                          skipped_but_linked(updated)].compact.join(" "))
    end

    # Undo or a merge can leave an event to review with its entry still in the calendar.
    def skipped_but_linked(events)
      left = events.count { |notice| notice[:status] == "skipped" && calendar_linked?(notice) }
      return if left.zero?

      "#{left} of the events just skipped #{pluralize(left, "is", "are")} still in Google Calendar. " \
        "Use Remove from Calendar in the Skipped tab to take #{pluralize(left, "it", "them")} out."
    end

    def kept_for_reminders(show_all)
      pending = scoped_non_past_notices(visible_notices, status: "pending", show_all: show_all, shown: nil)
      reminders_kept(pending.count { |notice| FieldLookup.reminder?(notice) })
    end

    def reminders_kept(kept)
      return if kept.zero?

      "Kept #{kept} #{pluralize(kept, "event")} with a reminder. " \
        "Remove the reminder to skip #{kept == 1 ? "it" : "them"}."
    end

    def scoped_non_past_notices(notices, status:, show_all:, shown: events_on_page)
      default_years = family_settings.default_year_groups
      ItemCounts.filter_by_year_groups(notices, default_year_groups: default_years, show_all: show_all).select do |n|
        n[:status] == status && !ItemCounts.notice_past?(n) && (shown.nil? || shown.include?(n[:fingerprint]))
      end
    end

    # The other parent, or a scan, may have added or skipped events that this
    # parent hasn't seen (public/js/own-changes.js).
    def events_on_page
      shown = request.params["shown"]
      safe_utf8(shown).split(",").to_set if shown.is_a?(String)
    end

    def events_redirect_path(show_all:)
      show_all ? "/events?all=1" : "/events"
    end

    def sync_notice_to_calendar(notice)
      sync_record_to_calendar(notice, sync_method: :sync_event, success_status: "approved") do |fingerprint, updates|
        deps[:repo].update_notice_sync(fingerprint, **updates, sent: notice)
      rescue Store::NotFoundError
        raise unless updates[:cal_event_id]

        saved_now = { needs_review: false, details_updated: false, no_school: NoSchool.answer_once_added(notice) }
        saved = deps[:repo].upsert_notice(fingerprint, notice.merge(updates, saved_now))
        # A scan never writes the tick, so it isn't saved with the rest.
        ticked = notice[:to_do_done_at]
        ticked ? deps[:repo].set_notice_to_do_done(fingerprint, ticked) : saved
      end
    end
  end
end
