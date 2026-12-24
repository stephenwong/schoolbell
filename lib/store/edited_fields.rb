# frozen_string_literal: true

require_relative "hash_helpers"

module SchoolBell
  module Store
    # Remembers which fields a parent changed by hand, so saving the same item
    # again from a newsletter leaves those alone and updates only the rest.
    module EditedFields
      include HashHelpers

      # A parent can only tick or untick "Action needed", so its text is always
      # the newsletter's: only unticking it is an edit to keep.
      def self.locked(data)
        fields = Array(data[:edited_fields]).map(&:to_sym)
        data[:action_required] ? fields - [:action_required] : fields
      end

      private

      def note_edits!(payload, existing_data, fields)
        changed = fields.select do |field|
          payload.key?(field) && comparable(payload[field]) != comparable(existing_data[field])
        end
        payload[:edited_fields] = Array(existing_data[:edited_fields]) | changed.map(&:to_s) if changed.any?
      end

      def keep_edits!(write_payload, existing_data, except: [])
        (EditedFields.locked(existing_data) - except).each { |field| write_payload[field] = existing_data[field] }
      end

      # The edit form can't tell a blank from a missing or false value.
      def comparable(value)
        value if said?(value)
      end
    end
  end
end
