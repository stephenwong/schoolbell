# frozen_string_literal: true

require_relative "collection_helpers"
require_relative "../extraction/sanitizer"
require_relative "../validation_constants"
require_relative "../year_groups"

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

      # Derived from the configured children once a `children` key exists on the
      # family document (even when empty); falls back to the legacy stored
      # `default_year_groups` for documents predating children.
      def get_default_year_groups # rubocop:disable Naming/AccessorMethodName
        data = fetch_family_data
        return [] unless data
        return derived_year_groups(data[:children]) if data.key?(:children)

        sanitize_default_year_groups(data[:default_year_groups])
      end

      def save_default_year_groups(groups, now: Time.now.utc)
        sanitized = sanitize_default_year_groups(groups)
        doc_ref = col(COLLECTION).doc(FAMILY_DOC_ID)
        transactional_upsert(doc_ref, { default_year_groups: sanitized, updated_at: now }, now)
        sanitized
      end

      # Returns nil when no `children` key has ever been saved (legacy settings),
      # otherwise the sanitized children array (possibly empty).
      def get_children # rubocop:disable Naming/AccessorMethodName
        data = fetch_family_data
        return nil unless data&.key?(:children)

        sanitize_children(data[:children])
      end

      def save_children(children, now: Time.now.utc)
        sanitized = sanitize_children(children)
        doc_ref = col(COLLECTION).doc(FAMILY_DOC_ID)
        transactional_upsert(doc_ref, { children: sanitized, updated_at: now }, now)
        sanitized
      end

      private

      def fetch_family_data
        fetch_record(COLLECTION, FAMILY_DOC_ID) { |_id, data| symbolize_keys(data) }
      end

      # Canonical allowlist filtering shared by save and the legacy read
      # path: scrub + strip each value, then keep PRIMARY_YEAR_GROUPS in
      # canonical order (deduplicated, fail-open to []).
      def sanitize_default_year_groups(groups)
        requested = Array(groups).map { |g| Extraction::Sanitizer.scrub_string(g).strip }.uniq
        YearGroups::PRIMARY_YEAR_GROUPS.select { |g| requested.include?(g) }
      end

      def derived_year_groups(raw_children)
        years = sanitize_children(raw_children).map { |child| child[:year_group] }
        YearGroups::PRIMARY_YEAR_GROUPS.select { |group| years.include?(group) }
      end

      def sanitize_children(raw_children)
        seen = {}
        sanitized = []
        Array(raw_children).each do |child|
          next unless child.is_a?(Hash)

          name = sanitize_child_name(child_field(child, :name))
          year = Extraction::Sanitizer.scrub_string(child_field(child, :year_group)).strip
          next if name.empty? || !YearGroups::PRIMARY_YEAR_GROUPS.include?(year)

          key = [name, year]
          next if seen.key?(key)

          seen[key] = true
          sanitized << { name: name, year_group: year }
          break if sanitized.size >= ValidationConstants::MAX_CHILDREN
        end
        sanitized
      end

      def sanitize_child_name(raw_name)
        scrubbed = Extraction::Sanitizer.scrub_string(raw_name)
                                        .gsub(Extraction::Sanitizer::CONTROL_AND_BIDI_REGEX, "")
        Extraction::Sanitizer.strip_html_tags(scrubbed)
                             .strip.gsub(/\s+/, " ")
                             .slice(0, ValidationConstants::MAX_CHILD_NAME_LENGTH).to_s.strip
      end

      def child_field(child, key)
        child.key?(key) ? child[key] : child[key.to_s]
      end
    end
  end
end
