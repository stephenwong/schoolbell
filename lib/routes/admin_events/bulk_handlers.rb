# frozen_string_literal: true

require_relative "../../app_helpers"
require_relative "../../field_lookup"
require_relative "../../item_counts"
require_relative "../route_params"
require_relative "../route_responses"

module SchoolBell
  # Skips the events a parent ticked, and takes that back (BL-005). Neither goes
  # by the family's years, because a parent can tick an event for any year.
  module AdminEventsBulkHandlers
    include RouteParams
    include RouteResponses

    UNREADABLE_SELECTION = "These events can't be found. Refresh the page and try again."
    SKIPPABLE = %w[pending approved].freeze
    NOTHING_ASKED = { entry: [], reminder: [] }.freeze
    SKIP_TIME = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z/

    private

    # Never calls Google. The page then takes each skipped event out of the calendar
    # with the button on its card. `removing` has the events that its question
    # covered, and `removing_entries` those that had an entry, not just a reminder.
    # So an entry or a reminder that it didn't cover is left alone.
    def handle_skip_selected(req)
      ticked = selected_fingerprints(req)
      asked = { entry: fingerprints_in(req, "removing_entries"), reminder: fingerprints_in(req, "removing") }
      kept = fingerprints_in(req, "with_reminder")
      notices = sort_notices_by_date(visible_notices)
      wanted = notices.select { |n| ticked.include?(n[:fingerprint]) && skippable?(n) && !reminder_gone?(n, kept) }
      saved, skipped, now = save_selected(wanted, from: SKIPPABLE, to: "skipped", may_be_linked: asked)
      listed = with_saved(notices, wanted, saved)
      undoable = skipped.reject { |n| FieldLookup.in_calendar?(n) }
      message = [*skip_message(ticked, skipped, listed, asked),
                 (undo_covers(undoable) if undoable.size < skipped.size)]
      respond_selected(req, listed, message,
                       changed: wanted + saved,
                       undo: { fingerprints: undoable.map { |n| n[:fingerprint] }, skipped_at: skip_time(now) })
    end

    def skippable?(notice) = SKIPPABLE.include?(notice[:status]) && !ItemCounts.notice_past?(notice)

    # A page opened before BL-044 told the parent that these would be kept.
    def reminder_gone?(notice, kept) = kept.include?(notice[:fingerprint]) && !FieldLookup.reminder?(notice)

    def skip_message(ticked, skipped, listed, asked)
      others = listed.select { |n| ticked.include?(n[:fingerprint]) } - skipped
      already = others.count { |n| already_skipped?(n, asked) }
      not_asked = others.count { |n| not_asked?(n, asked) }
      [skipped.empty? ? "No events were skipped." : "Skipped #{count_events(skipped)}.",
       ("#{already} #{pluralize(already, "event was", "events were")} already skipped." if already.positive?),
       not_asked_about(not_asked),
       left_alone(ticked.size - skipped.size - already - not_asked, "passed or changed since you opened this page")]
    end

    def not_asked?(notice, asked)
      skippable?(notice) && FieldLookup.in_calendar?(notice) && !covered?(notice, asked)
    end

    # Skipped by the other parent first. The page still takes these out, so they
    # aren't left alone.
    def already_skipped?(notice, asked)
      notice[:status] == "skipped" && FieldLookup.in_calendar?(notice) && covered?(notice, asked)
    end

    def covered?(notice, asked)
      asked[FieldLookup.calendar_linked?(notice) ? :entry : :reminder].include?(notice[:fingerprint])
    end

    def not_asked_about(count)
      return if count.zero?

      "Left #{count} #{pluralize(count, "event")} alone because you weren't asked about removing " \
        "#{pluralize(count, "it", "them")} from Google Calendar."
    end

    # The rest have Undo on their own cards.
    def undo_covers(events)
      return if events.empty?

      "Undo brings back the #{count_events(events)} that #{pluralize(events.size, "wasn't", "weren't")} " \
        "in Google Calendar."
    end

    # The time of the skip tells it apart from a later one by the other parent.
    def handle_restore_selected(req)
      ticked = selected_fingerprints(req)
      skipped_at = safe_utf8(req.params["skipped_at"])
      req.halt 422, UNREADABLE_SELECTION unless skipped_at.match?(SKIP_TIME)
      notices = sort_notices_by_date(visible_notices)
      wanted = notices.select do |n|
        ticked.include?(n[:fingerprint]) && n[:status] == "skipped" && !FieldLookup.in_calendar?(n) &&
          skip_time(n[:updated_at]) == skipped_at
      end
      saved, restored = save_selected(wanted, from: "skipped", to: "pending", may_be_linked: NOTHING_ASKED)
      left = ticked.size - restored.size
      message = [restored.empty? ? "No events were brought back." : "Brought back #{count_events(restored)}.",
                 left_alone(left, "changed since you skipped #{pluralize(left, "it", "them")}")]
      respond_selected(req, with_saved(notices, wanted, saved), message, changed: wanted + saved)
    end

    def selected_fingerprints(req)
      fingerprints = fingerprints_in(req, "fingerprints")
      req.halt 422, "Select at least one event first" if fingerprints.empty?
      fingerprints
    end

    def fingerprints_in(req, name)
      list = req.params[name] || ""
      fingerprints = list.is_a?(String) ? safe_utf8(list).split(",") : [nil]
      fingerprints.uniq.each do |fingerprint|
        halt_unless_valid_fingerprint!(fingerprint, status: 422, message: UNREADABLE_SELECTION)
      end
    end

    def skip_time(time) = time&.getutc&.iso8601(6)

    # Returns the events as they are saved now, the ones this request changed and when.
    # The store also gives back events that the other parent changed first, so
    # only the time of the save tells them apart. Firestore keeps microseconds.
    def save_selected(wanted, from:, to:, may_be_linked:)
      now = Time.now.utc.floor(6)
      saved = deps[:repo].bulk_update_notice_sync(
        wanted.map { |n| n[:fingerprint] },
        status: to, expected_status: from, now: now, may_be_linked: may_be_linked
      )
      changed = saved.select { |n| n[:status] == to && n[:updated_at] == now }
      [saved, changed, now]
    end

    # Drops an event that was merged or deleted between the read and the save.
    def with_saved(notices, wanted, saved)
      saved_by_fp = saved.to_h { |n| [n[:fingerprint], n] }
      sent = wanted.to_set { |n| n[:fingerprint] }
      notices.filter_map { |n| sent.include?(n[:fingerprint]) ? saved_by_fp[n[:fingerprint]] : n }
             .reject { |n| n[:status] == "merged" }
    end

    def respond_selected(req, notices, message, changed:, undo: nil)
      render_notice_list_or_redirect(
        req, redirect_to: events_redirect_path(show_all: req.params["all"] == "1"), notices: notices,
             merge_message: message.compact.join(" "), changed: changed, undo: undo
      )
    end

    def count_events(events) = "#{events.size} #{pluralize(events.size, "event")}"

    def left_alone(count, reason)
      return if count.zero?

      "Left #{count} #{pluralize(count, "event")} alone because #{pluralize(count, "it has", "they have")} #{reason}."
    end
  end
end
