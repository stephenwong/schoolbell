# frozen_string_literal: true

require_relative "../../field_lookup"
require_relative "../../to_dos"
require_relative "../calendar_removal"
require_relative "../route_responses"

module SchoolBell
  # The buttons for a to-do and its calendar reminder (BL-003).
  module AdminEventsReminderHandlers
    include CalendarRemoval
    include RouteResponses

    REMINDER_NOT_OFFERED = "A reminder can't be added or updated for this to-do. Refresh the page and try again."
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
      req.post("reminder") { handle_reminder(req, notice) }
      req.post("reminder_remove") do
        respond_notice(req, take_reminder_out(notice, skipped_only: req.params["skipped_only"] == "1"))
      end
    end

    def close_to_do(req, ticked)
      ticked = take_reminder_out(ticked, lead: SAVED) if FieldLookup.reminder?(ticked)
      respond_notice(req, ticked)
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
      still_in_calendar(current_event(fingerprint), ["the reminder"], [{ sync_reconsent: error.status_code == 401 }],
                        SAVED)
    end
  end
end
