# frozen_string_literal: true

require_relative "../../field_lookup"
require_relative "../../to_dos"

module SchoolBell
  module Store
    # Refused because a to-do reminder is still in Google Calendar.
    class ReminderError < ArgumentError; end

    # The tick and the reminder link on an event (BL-003). Scans write neither.
    module NoticeStoreToDoOps
      NO_REMINDER = { reminder_event_id: nil, reminder_date: nil, reminder_text: nil }.freeze

      def set_to_do_done(fingerprint, done_at)
        update_active(fingerprint, { to_do_done_at: done_at })
      end

      # Nil when the event has gone or its to-do is no longer open, so that the
      # caller can take the new calendar entry out again.
      # `replacing` is the link that was being updated. If the other parent has
      # removed it meanwhile, it isn't saved again.
      def save_reminder(fingerprint, event_id:, date:, text:, replacing: nil)
        link = { reminder_event_id: event_id, reminder_date: date, reminder_text: text }
        result = conditional_transactional_update(
          col(NoticeStore::COLLECTION).doc(fingerprint.to_s), link,
          now: Time.now.utc, not_found_message: fingerprint.to_s
        ) { |data| ToDos.open?(data) && (replacing.nil? || data[:reminder_event_id] == replacing) }
        result && normalize(result[0], result[1])
      rescue NotFoundError
        nil
      end

      # For an entry that couldn't be taken out again. It goes on the event, or
      # the one it was merged into, so that a card offers Remove. False if not.
      def keep_reminder_link(fingerprint, event_id:, date:, text:)
        link = { reminder_event_id: event_id, reminder_date: date, reminder_text: text, updated_at: Time.now.utc }
        @client.transaction do |tx|
          _id, doc_ref, data = read_kept_event(tx, fingerprint.to_s)
          next false if data.nil? || (FieldLookup.reminder?(data) && data[:reminder_event_id] != event_id)

          tx.update(doc_ref, link)
          true
        end
      end

      # An open to-do must be as it was before Google was called, so this can't lose
      # a reminder that the other parent has just added back. A closed one can't be
      # given a reminder, so an edit or a scan meanwhile doesn't matter.
      def clear_reminder(fingerprint, event_id:, updated_at:)
        result = conditional_transactional_update(
          col(NoticeStore::COLLECTION).doc(fingerprint.to_s), NO_REMINDER,
          now: Time.now.utc, not_found_message: "Notice #{fingerprint} not found"
        ) { |data| data[:reminder_event_id] == event_id && (data[:updated_at] == updated_at || !ToDos.open?(data)) }
        result ? normalize(result[0], result[1]) : get(fingerprint)
      end
    end
  end
end
