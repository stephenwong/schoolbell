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
    SKIP_TIME = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z/

    private

    def handle_skip_selected(req)
      ticked = selected_fingerprints(req)
      notices = sort_notices_by_date(visible_notices)
      held, wanted = held_and_wanted(notices, ticked, safe_utf8(req.params["with_reminder"]).split(","))
      saved, skipped, now = save_selected(wanted, from: "pending", to: "skipped")
      kept = (held + saved).count { |n| n[:status] == "pending" && FieldLookup.reminder?(n) }
      message = [skipped.empty? ? "No events were skipped." : "Skipped #{count_events(skipped)}.",
                 reminders_kept(kept),
                 left_alone(ticked.size - skipped.size - kept, "passed or changed since you opened this page")]
      respond_selected(req, with_saved(notices, wanted, saved), message,
                       changed: wanted + saved, undo: { fingerprints: skipped, skipped_at: skip_time(now) })
    end

    # The page said that `staying` would be kept, and left them out of its question,
    # so they stay even if the other parent has removed their reminder since.
    def held_and_wanted(notices, ticked, staying)
      to_review = notices.select do |n|
        ticked.include?(n[:fingerprint]) && n[:status] == "pending" && !ItemCounts.notice_past?(n)
      end
      to_review.partition { |n| staying.include?(n[:fingerprint]) }
    end

    # The time of the skip tells it apart from a later one by the other parent.
    def handle_restore_selected(req)
      ticked = selected_fingerprints(req)
      skipped_at = safe_utf8(req.params["skipped_at"])
      req.halt 422, UNREADABLE_SELECTION unless skipped_at.match?(SKIP_TIME)
      notices = sort_notices_by_date(visible_notices)
      wanted = notices.select do |n|
        ticked.include?(n[:fingerprint]) && n[:status] == "skipped" && !calendar_linked?(n) &&
          skip_time(n[:updated_at]) == skipped_at
      end
      saved, restored = save_selected(wanted, from: "skipped", to: "pending")
      left = ticked.size - restored.size
      message = [restored.empty? ? "No events were brought back." : "Brought back #{count_events(restored)}.",
                 left_alone(left, "changed since you skipped #{pluralize(left, "it", "them")}")]
      respond_selected(req, with_saved(notices, wanted, saved), message, changed: wanted + saved)
    end

    def selected_fingerprints(req)
      list = req.params["fingerprints"] || ""
      fingerprints = list.is_a?(String) ? safe_utf8(list).split(",") : [nil]
      req.halt 422, "Select at least one event first" if fingerprints.empty?
      fingerprints.uniq.each do |fingerprint|
        halt_unless_valid_fingerprint!(fingerprint, status: 422, message: UNREADABLE_SELECTION)
      end
    end

    def skip_time(time) = time&.getutc&.iso8601(6)

    # Returns the events as they are saved now, the IDs this request changed and when.
    # The store also gives back events that the other parent changed first, so
    # only the time of the save tells them apart. Firestore keeps microseconds.
    def save_selected(wanted, from:, to:)
      now = Time.now.utc.floor(6)
      saved = deps[:repo].bulk_update_notice_sync(
        wanted.map { |n| n[:fingerprint] }, status: to, expected_status: from, now: now
      )
      changed = saved.select { |n| n[:status] == to && n[:updated_at] == now }
      [saved, changed.map { |n| n[:fingerprint] }, now]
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
