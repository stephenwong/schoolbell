# frozen_string_literal: true

require_relative "../../field_lookup"
require_relative "../../to_dos"
require_relative "../calendar_sync_action"
require_relative "../route_responses"

module SchoolBell
  # The buttons for a to-do and its calendar reminder (BL-003). A tick or a skip
  # is saved before Google is called, so a failure there can't lose it.
  module AdminEventsReminderHandlers
    include CalendarSyncAction
    include RouteResponses

    REMINDER_NOT_OFFERED = "A reminder can't be added or updated for this to-do. Refresh the page and try again."
    REMOVE_FAILED = "Saved, but the reminder is still in Google Calendar. Use Remove reminder to try again."
    WEEK_PAGE = "/week"

    private

    def dispatch_to_do_action(req, fingerprint, notice)
      req.post("to_do_done") do
        ticked = deps[:repo].set_notice_to_do_done(fingerprint, Time.now.utc)
        from_week?(req) ? return_to_week(req, ticked) : close_to_do(req, ticked)
      end
      req.post("to_do_undo") do
        reopened = deps[:repo].set_notice_to_do_done(fingerprint, nil)
        from_week?(req) ? req.redirect(WEEK_PAGE) : respond_notice(req, reopened)
      end
      req.post("skip") { close_to_do(req, deps[:repo].update_notice_sync(fingerprint, status: "skipped")) }
      req.post("reminder") { handle_reminder(req, notice) }
      req.post("reminder_remove") { respond_notice(req, remove_reminder(notice)) }
    end

    # Ticking or skipping takes the reminder out of Google Calendar.
    def close_to_do(req, notice)
      return respond_notice(req, notice) unless FieldLookup.reminder?(notice)

      # Read again, so that the check on updated_at sees this save.
      event = deps[:repo].get_notice(notice[:fingerprint])
      req.halt 404, "Notice not found" unless event

      respond_notice(req, remove_reminder(event, failed: REMOVE_FAILED))
    end

    # The plain forms on This week (BL-036).
    def from_week?(req)
      !htmx_request? && req.params["return_to"] == WEEK_PAGE
    end

    # Opens the event's card instead if its reminder is still linked, because
    # only the card has a Remove button.
    def return_to_week(req, ticked)
      event = with_reminder_left(ticked)
      return req.redirect("#{WEEK_PAGE}?done=#{ticked[:fingerprint]}") unless event

      req.redirect(newsletter_item_href(event, kind: :events,
                                               default_year_groups: family_settings.default_year_groups))
    end

    # The saved event decides, not the result of the removal: the event may have
    # been changed or deleted since the tick, or while Google was answering.
    def with_reminder_left(ticked)
      return unless FieldLookup.reminder?(ticked)

      event = saved_with_reminder(ticked)
      return unless event

      remove_reminder(event)
      saved_with_reminder(ticked)
    rescue Store::NotFoundError
      nil
    end

    def saved_with_reminder(notice)
      event = deps[:repo].get_notice(notice[:fingerprint])
      event if event && FieldLookup.reminder?(event)
    end

    def remove_reminder(notice, failed: nil)
      return notice unless FieldLookup.reminder?(notice)

      result = with_calendar_sync(notice) do |calendar|
        calendar.remove_reminder(notice[:reminder_event_id])
        deps[:repo].clear_notice_reminder(notice[:fingerprint], event_id: notice[:reminder_event_id],
                                                                updated_at: notice[:updated_at])
      end
      result[:sync_error] && failed ? result.merge(sync_error: remove_failed_message(result)) : result
    end

    def remove_failed_message(result)
      return REMOVE_FAILED unless result[:sync_reconsent]

      "#{REMOVE_FAILED} #{CalendarSyncAction::CALENDAR_AUTH_EXPIRED_MESSAGE}"
    end

    def handle_reminder(req, notice)
      offered = ToDos.reminder(notice)
      req.halt 422, REMINDER_NOT_OFFERED unless %i[add new_date new_details].include?(offered)

      saved = with_calendar_sync(notice) { |calendar| save_reminder(calendar, notice, offered) }
      # One that had to be taken out again doesn't finish Getting started.
      @calendar_saved = true if saved && !saved[:sync_error] && FieldLookup.reminder?(saved)
      return respond_notice(req, saved) if saved

      # The event was deleted meanwhile, so its card goes.
      htmx_request? ? "" : req.redirect("/events")
    end

    def save_reminder(calendar, notice, offered)
      record = with_matching_children(notice)
      result = offered == :add ? calendar.add_reminder(record) : calendar.update_reminder(record)
      link = { event_id: result[:cal_event_id], date: ToDos.due_date(notice).iso8601,
               text: ToDos.reminder_text(notice) }
      replacing = notice[:reminder_event_id] unless offered == :add
      deps[:repo].save_notice_reminder(notice[:fingerprint], **link, replacing: replacing) ||
        withdraw_reminder(calendar, notice, link)
    end

    # The to-do was closed, merged or deleted while Google was answering. Returns
    # the event to show, which is nil if it has been deleted.
    def withdraw_reminder(calendar, notice, link)
      fingerprint = notice[:fingerprint]
      begin
        calendar.remove_reminder(link[:event_id])
      rescue Calendar::SyncError => e
        return left_in_calendar(fingerprint, link, e) || raise
      end
      current = current_event(fingerprint)
      return current unless current && current[:fingerprint] == fingerprint

      deps[:repo].clear_notice_reminder(fingerprint, event_id: link[:event_id], updated_at: current[:updated_at])
    end

    # The card to show for an entry that couldn't be taken out, with its Remove
    # button. Nil if no event could keep the link.
    def left_in_calendar(fingerprint, link, error)
      unless deps[:repo].keep_notice_reminder_link(fingerprint, **link)
        deps[:logger].error(event: "reminder_orphaned", message: "A calendar reminder could not be removed",
                            fingerprint: fingerprint, cal_event_id: link[:event_id])
        return
      end

      deps[:logger].warn(event: "calendar_sync_failed", message: error.message, error_class: error.class.name,
                         status_code: error.status_code)
      calendar_sync_error(current_event(fingerprint), error.status_code == 401 ? 401 : 502,
                          remove_failed_message(sync_reconsent: error.status_code == 401))
    end

    # The event, or the one it has been merged into.
    def current_event(fingerprint)
      event = deps[:repo].get_notice(fingerprint)
      seen = [fingerprint]
      while event && event[:status] == "merged" && !seen.include?(event[:merged_into])
        seen << event[:merged_into]
        event = deps[:repo].get_notice(event[:merged_into])
      end
      event
    end
  end
end
