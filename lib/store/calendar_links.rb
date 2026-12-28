# frozen_string_literal: true

require_relative "../field_lookup"

module SchoolBell
  module Store
    # Taking an event or routine out of Google Calendar, and bringing back a skipped
    # one (BL-044). Each checks the saved item, because the other parent may have
    # changed it meanwhile. Both return the item as it is now.
    module CalendarLinks
      NO_LINK = { cal_event_id: nil, sync_status: "unsynced" }.freeze

      # An item added back keeps its link, even to an entry with the same ID.
      def clear_calendar_link(fingerprint, event_id:, now: Time.now.utc)
        change_link(fingerprint, now) do |saved|
          no_link if saved[:cal_event_id] == event_id && !FieldLookup::ADDED_STATUSES.include?(saved[:status])
        end
      end

      def bring_back(fingerprint, now: Time.now.utc)
        change_link(fingerprint, now) { |saved| to_review(saved) if saved[:status] == "skipped" }
      end

      private

      def no_link = NO_LINK

      # Not back to added: its entry may have been deleted in Google Calendar.
      def to_review(saved)
        calendar_linked?(saved) ? { status: "pending", sync_status: "unsynced" } : { status: "pending" }
      end

      # Saves nothing if the block returns nil. A linked item with no date never
      # expires, so the expiry date is worked out again.
      def change_link(fingerprint, now)
        doc_ref = col(self.class::COLLECTION).doc(fingerprint.to_s)
        @client.transaction do |tx|
          id, saved = read_in_transaction(tx, doc_ref, "#{fingerprint} not found in #{self.class::COLLECTION}")
          updates = yield(saved)
          next normalize(id, saved) unless updates

          changed = saved.merge(updates, updated_at: now)
          changed[:expires_at] = compute_expires_at(last_date(changed), now, calendar_linked: calendar_linked?(changed))
          tx.update(doc_ref, changed.slice(*updates.keys, :updated_at, :expires_at))
          normalize(id, changed)
        end
      end
    end
  end
end
