# frozen_string_literal: true

require_relative "../../prep_details"

module SchoolBell
  module Store
    # "Use this" on a suggestion of what to bring or wear (BL-002).
    module NoticeStorePrepOps
      NOTHING_TO_USE = "There is no suggestion to use any more."

      # A note that a parent cleared earlier is let go, so that a later
      # newsletter's note can still replace the suggestion.
      def use_prep_idea(fingerprint)
        @client.transaction do |tx|
          id, doc_ref, data = read_event_to_update(tx, fingerprint.to_s, link: nil)
          raise ArgumentError, NOTHING_TO_USE unless PrepDetails.idea(data)

          payload = { prep_idea_used: true, updated_at: Time.now.utc,
                      edited_fields: Array(data[:edited_fields]) - ["prep_notes"] }
          tx.update(doc_ref, payload)
          normalize(id, data.merge(payload))
        end
      end
    end
  end
end
