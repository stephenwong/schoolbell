# frozen_string_literal: true

require_relative "../field_lookup"
require_relative "calendar_sync_action"

module SchoolBell
  # Takes an event or routine out of Google Calendar (BL-044), and the reminder for
  # a to-do (BL-003). What the parent did is saved before Google is called, so a
  # failure there can't lose it. What is still linked at the end decides the reply.
  module CalendarRemoval
    include CalendarSyncAction

    REPO_CALLS = {
      event: { get: :get_notice, save: :update_notice_sync, unlink: :clear_notice_calendar_link },
      routine: { get: :get_routine, save: :update_routine_sync, unlink: :clear_routine_calendar_link }
    }.freeze
    SAVED = "Saved, but "
    REMINDER_GONE = "The reminder was removed, but the event was changed at the same moment. " \
                    "Press Remove reminder to clear it here, then add it again if you still need it."

    private

    # The page sends this only once the parent has said yes (public/js/own-changes.js).
    def asked_to_remove? = request.params["remove_entry"] == "1"

    def skip_item(kind, item)
      return item.merge(calendar_note: not_skipped_note(kind, item)) if calendar_linked?(item) && !asked_to_remove?

      take_out(kind, deps[:repo].public_send(REPO_CALLS.dig(kind, :save), item[:fingerprint], status: "skipped"),
               lead: SAVED)
    end

    def not_skipped_note(kind, item)
      return "This #{kind} is still in Google Calendar." if item[:status] == "skipped"

      "This #{kind} is in Google Calendar now, so it wasn't skipped. " \
        "Refresh the page, then press Skip to remove it there too."
    end

    # An old page can still have the button after the other parent brought the item back.
    def remove_from_calendar(kind, item)
      return item unless item[:status] == "skipped" && calendar_linked?(item)
      return item.merge(calendar_note: refresh_note(kind)) unless asked_to_remove?

      take_out(kind, item)
    end

    # A page opened before BL-044 can show the button, but can't ask the question.
    def refresh_note(kind)
      "This #{kind} is still in Google Calendar. Refresh the page, then press Remove from Calendar."
    end

    # Reads the item again before each call, because the other parent may bring it back.
    # `tried` has each calendar ID it called Google for, with nil or what went wrong.
    def take_out(kind, item, lead: "")
      return item unless FieldLookup.in_calendar?(item)

      tried = {}
      if FieldLookup.reminder?(item)
        saved = saved_item(kind, item)
        tried[saved[:reminder_event_id]] = remove_reminder(saved) if saved[:status] == "skipped"
      end
      if asked_to_remove?
        saved = saved_item(kind, item)
        tried[saved[:cal_event_id]] = remove_entry(kind, saved) if saved[:status] == "skipped"
      end
      removal_result(kind, item, tried, lead)
    end

    # For a tick, or Remove reminder. The event's own entry stays. Reads the event
    # again, so that the check on updated_at sees a tick that was just saved.
    # `skipped_only` is for the Events bar, which presses Remove reminder on events
    # it has just skipped. The other parent may have brought one back.
    def take_reminder_out(event, lead: "", skipped_only: false)
      saved = saved_item(:event, event)
      return event_now(event) if skipped_only && saved[:status] != "skipped"

      tried = { saved[:reminder_event_id] => remove_reminder(saved) }
      now = event_now(event)
      return removed(now) unless FieldLookup.reminder?(now) && same_item?(now, event)
      return removed(now).merge(calendar_note: REMINDER_GONE) if gone?(tried, now[:reminder_event_id])

      still_in_calendar(now, ["the reminder"], tried.values.compact, lead)
    end

    # Both give nil, or what went wrong.
    def remove_reminder(event)
      return unless FieldLookup.reminder?(event)

      with_calendar_sync({}) do |calendar|
        calendar.remove_reminder(event[:reminder_event_id])
        deps[:repo].clear_notice_reminder(event[:fingerprint], event_id: event[:reminder_event_id],
                                                               updated_at: event[:updated_at])
        nil
      end
    end

    def remove_entry(kind, item)
      return unless calendar_linked?(item)

      with_calendar_sync({}) do |calendar|
        calendar.remove_entry(item[:cal_event_id])
        deps[:repo].public_send(REPO_CALLS.dig(kind, :unlink), item[:fingerprint], event_id: item[:cal_event_id])
        nil
      end
    end

    # Google removed it, even if the item was changed meanwhile and kept the link.
    def gone?(tried, event_id) = !event_id.nil? && tried.key?(event_id) && tried[event_id].nil?

    def removal_result(kind, item, tried, lead)
      now = kind == :event ? event_now(item) : saved_item(kind, item)
      left = [("the entry" if calendar_linked?(now)), ("the reminder" if FieldLookup.reminder?(now))].compact
      return removed(now) if left.empty? || !same_item?(now, item)

      note = changed_meanwhile(kind, now, tried)
      note ? removed(now).merge(calendar_note: note) : still_in_calendar(now, left, tried.values.compact, lead)
    end

    # What to say if the other parent changed the item, which isn't an error.
    def changed_meanwhile(kind, now, tried)
      if now[:status] != "skipped"
        note = brought_back_note(kind, now, tried)
        gone?(tried, now[:reminder_event_id]) ? "#{note} #{REMINDER_GONE}" : note
      elsif calendar_linked?(now) && !asked_to_remove? && tried.values.none?
        "This #{kind} was just added to Google Calendar. Use Remove from Calendar to take it out."
      end
    end

    def brought_back_note(kind, now, tried)
      return "This #{kind} was brought back just now." unless calendar_linked?(now)
      if gone?(tried, now[:cal_event_id])
        return "This #{kind} was added back just as its entry was removed. Press Update Calendar to check it."
      end

      "This #{kind} was brought back just now, so its entry was left in Google Calendar."
    end

    # No failure means that something else was added meanwhile, which isn't an error.
    def still_in_calendar(item, left, failures, lead)
      expired = failures.any? { |failure| failure[:sync_reconsent] }
      button = item[:status] == "skipped" && calendar_linked?(item) ? "Remove from Calendar" : "Remove reminder"
      text = "#{lead}#{left.join(" and ")} #{left.one? ? "is" : "are"} still in Google Calendar. " \
             "Use #{button} to try again."
      text = "#{text} #{CALENDAR_AUTH_EXPIRED_MESSAGE}" if expired
      return removed(item).merge(calendar_note: text[0].upcase + text[1..]) if failures.empty?

      calendar_sync_error(item, expired ? 401 : 502, text[0].upcase + text[1..])
    end

    # A failed call set the status, but the item may have been unlinked since.
    def removed(item)
      response.status = 200
      item
    end

    def saved_item(kind, item)
      deps[:repo].public_send(REPO_CALLS.dig(kind, :get), item[:fingerprint]) ||
        raise(Store::NotFoundError, "#{item[:fingerprint]} not found")
    end

    # Once nothing is linked, the event can be merged into another one.
    def event_now(event) = current_event(event[:fingerprint]) || saved_item(:event, event)

    def same_item?(one, other) = one[:fingerprint] == other[:fingerprint]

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

    # Why an item can't be deleted or made a routine yet.
    def linked_refusal(kind, item)
      return "This #{kind} is still in Google Calendar. Press Remove from Calendar first." if item[:status] == "skipped"

      "This #{kind} is in Google Calendar. Press Skip to take it out, then Undo, and try again."
    end
  end
end
