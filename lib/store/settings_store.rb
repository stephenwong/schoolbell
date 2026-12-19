# frozen_string_literal: true

require_relative "collection_helpers"
require_relative "../view_helpers"

module SchoolBell
  module Store
    class SettingsStore
      include CollectionHelpers

      COLLECTION = "settings"
      FAMILY_DOC_ID = "family"

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def get_default_year_groups # rubocop:disable Naming/AccessorMethodName
        fetch_record(COLLECTION, FAMILY_DOC_ID) { |_id, data| Array(symbolize_keys(data)[:default_year_groups]) } || []
      end

      def save_default_year_groups(groups, now: Time.now.utc)
        requested = Array(groups).map { |g| g.to_s.strip }.uniq
        sanitized = ViewHelpers::PRIMARY_YEAR_GROUPS.select { |g| requested.include?(g) }
        doc_ref = col(COLLECTION).doc(FAMILY_DOC_ID)
        transactional_upsert(doc_ref, { default_year_groups: sanitized, updated_at: now }, now)
        sanitized
      end
    end
  end
end
