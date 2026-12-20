# frozen_string_literal: true

require_relative "collection_helpers"

module SchoolBell
  module Store
    class NewsletterStore
      include CollectionHelpers

      MAX_LIST_LIMIT = 100
      TTL_DAYS = 365
      SECONDS_PER_DAY = CollectionHelpers::SECONDS_PER_DAY

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def get(sha256)
        fetch_record("newsletters", sha256) { |id, data| normalize(id, data) }
      end

      def list
        col("newsletters").limit(MAX_LIST_LIMIT).get.map { |snap| normalize(snap.document_id, snap.data) }
      end

      def save(sha256, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = {
          sha256: sha256.to_s, source_url: data[:source_url], newsletter_title: data[:newsletter_title],
          char_count: data[:char_count], byte_size: data[:byte_size], model_used: data[:model_used],
          status: data[:status], error_reason: data[:error_reason], parsed_at: data[:parsed_at],
          updated_at: now, expires_at: now + (TTL_DAYS * SECONDS_PER_DAY)
        }.compact
        payload[:error_reason] = data[:error_reason] if data.key?(:error_reason)

        normalize(sha256.to_s, transactional_upsert(col("newsletters").doc(sha256.to_s), payload, now))
      end

      def normalize(id, raw)
        data = symbolize_keys(raw)
        {
          sha256: id,
          source_url: data[:source_url],
          newsletter_title: data[:newsletter_title],
          char_count: data[:char_count],
          byte_size: data[:byte_size],
          model_used: data[:model_used],
          status: data[:status] || "ok",
          error_reason: data[:error_reason],
          parsed_at: data[:parsed_at],
          created_at: data[:created_at],
          updated_at: data[:updated_at]
        }
      end
    end
  end
end
