# frozen_string_literal: true

require_relative "../ingestion/heading_date_parser"
require_relative "../validation_constants"
require_relative "collection_helpers"

module SchoolBell
  module Store
    class NewsletterStore
      include CollectionHelpers

      COLLECTION = "newsletters"
      MAX_LIST_LIMIT = 100
      TTL_DAYS = 365
      PASSTHROUGH_FIELDS = %i[
        source_url newsletter_title newsletter_date newsletter_heading newsletter_heading_date
        char_count byte_size model_used status error_reason parsed_at
      ].freeze
      CLEARABLE_FIELDS = %i[error_reason newsletter_date newsletter_heading newsletter_heading_date].freeze

      def get(sha256)
        fetch_record(COLLECTION, sha256) { |id, data| normalize(id, data) }
      end

      def list
        fetch_all_pages(COLLECTION, page_size: MAX_LIST_LIMIT).map { |snap| normalize(snap.document_id, snap.data) }
      end

      def save(sha256, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = data.slice(*PASSTHROUGH_FIELDS).merge(
          sha256: sha256.to_s,
          updated_at: now, expires_at: now + (TTL_DAYS * CollectionHelpers::SECONDS_PER_DAY)
        ).compact
        CLEARABLE_FIELDS.each do |field|
          payload[field] = data[field] if data.key?(field)
        end

        normalize(sha256.to_s, transactional_upsert(col(COLLECTION).doc(sha256.to_s), payload, now))
      end

      def delete(sha256) # rubocop:disable Naming/PredicateMethod
        doc_ref = col(COLLECTION).doc(sha256.to_s)
        @client.transaction do |tx|
          snap = tx.get(doc_ref)
          raise NotFoundError, "Newsletter #{sha256} not found" unless snap.exists?

          tx.delete(doc_ref)
        end
        true
      end

      def normalize(id, raw)
        data = symbolize_keys(raw)
        PASSTHROUGH_FIELDS.to_h { |field| [field, nil] }
                          .merge(data.slice(*PASSTHROUGH_FIELDS))
                          .merge(
                            newsletter_date: effective_newsletter_date(data),
                            newsletter_heading: normalize_heading(data[:newsletter_heading]),
                            newsletter_heading_date: normalize_heading_date(data),
                            status: data[:status] || "ok",
                            sha256: id,
                            created_at: data[:created_at],
                            updated_at: data[:updated_at]
                          )
      end

      private

      # Effective date is always an ISO8601 String or nil: the stored value
      # re-validated through the same strict gate the Sanitizer uses, else
      # the local date of parsed_at for legacy/failed rows.
      def normalize_heading(value)
        text = value.to_s.strip
        text.empty? ? nil : text
      end

      # Heading dates have no scanned-date fallback of their own: the view falls
      # back to the effective newsletter_date instead. A record saved before its
      # kind of heading could be read gets its date from the heading here, so a
      # rescan can still tell which issue it is (ADR-026).
      def normalize_heading_date(data)
        ValidationConstants.normalize_iso_date(data[:newsletter_heading_date].to_s.strip) ||
          Ingestion::HeadingDateParser.parse(data[:newsletter_heading],
                                             reference_date: local_timestamp_date(data[:parsed_at]))
      end

      def effective_newsletter_date(data)
        stored = ValidationConstants.normalize_iso_date(data[:newsletter_date].to_s.strip)
        return stored if stored

        local_timestamp_date(data[:parsed_at])&.iso8601
      end

      def local_timestamp_date(value)
        return value.getlocal.to_date if value.respond_to?(:getlocal)
        return value.to_time.getlocal.to_date if value.respond_to?(:to_time)

        nil
      rescue StandardError
        nil
      end
    end
  end
end
