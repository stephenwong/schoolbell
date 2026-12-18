# frozen_string_literal: true

require_relative "collection_helpers"

module SchoolBell
  module Store
    class NoticeStore
      include CollectionHelpers

      MUTABLE_NOTICE_FIELDS = %i[
        title start_date end_date start_time end_time all_day
        year_groups location action_required deadline
      ].freeze
      UPSERTABLE_NOTICE_FIELDS = (MUTABLE_NOTICE_FIELDS + %i[
        status cal_event_id newsletter_sha256 sync_status confidence source_quote section_name needs_review
      ]).freeze

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def get(fingerprint)
        fetch_record("notices", fingerprint) { |id, data| normalize(id, data) }
      end

      def list(newsletter_sha256: nil)
        query = col("notices")
        query = query.where(:newsletter_sha256, :==, newsletter_sha256.to_s) if newsletter_sha256
        query.get.map { |snap| normalize(snap.document_id, snap.data) }
      end

      def upsert(fingerprint, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = extract_notice_payload(fingerprint.to_s, data).merge(updated_at: now)
        doc_ref = col("notices").doc(fingerprint.to_s)
        normalize(fingerprint.to_s, transactional_upsert(doc_ref, payload, now))
      end

      def update_fields(fingerprint, params)
        update_existing(fingerprint, filter_mutable_fields(params))
      end

      def update_sync(fingerprint, status: nil, cal_event_id: nil, sync_status: nil)
        updates = { status: status, cal_event_id: cal_event_id, sync_status: sync_status }.compact
        update_existing(fingerprint, updates)
      end

      def normalize(id, raw)
        data = symbolize_keys(raw)
        {
          fingerprint: id, title: data[:title], start_date: data[:start_date], end_date: data[:end_date],
          start_time: data[:start_time], end_time: data[:end_time],
          all_day: data.fetch(:all_day, false) == true, year_groups: Array(data[:year_groups]),
          location: data[:location], action_required: data.fetch(:action_required, false) == true,
          deadline: data[:deadline], status: data[:status] || "pending", cal_event_id: data[:cal_event_id],
          newsletter_sha256: data[:newsletter_sha256], sync_status: data[:sync_status] || "unsynced",
          confidence: data[:confidence], source_quote: data[:source_quote], section_name: data[:section_name],
          needs_review: data[:needs_review], created_at: data[:created_at], updated_at: data[:updated_at]
        }
      end

      private

      def update_existing(fingerprint, updates)
        doc_ref = col("notices").doc(fingerprint.to_s)
        snap = doc_ref.get
        raise NotFoundError, "Notice #{fingerprint} not found" unless snap.exists?

        payload = updates.merge(updated_at: Time.now.utc)
        doc_ref.update(payload)

        normalize(snap.document_id, symbolize_keys(snap.data).merge(payload))
      end

      def filter_mutable_fields(params)
        symbolize_keys(params).slice(*MUTABLE_NOTICE_FIELDS)
      end

      def extract_notice_payload(fingerprint, data)
        { fingerprint: fingerprint }.merge(data.slice(*UPSERTABLE_NOTICE_FIELDS))
      end
    end
  end
end
