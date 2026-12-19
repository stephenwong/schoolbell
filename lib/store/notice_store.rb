# frozen_string_literal: true

require "date"
require_relative "collection_helpers"

module SchoolBell
  module Store
    class NoticeStore
      include CollectionHelpers

      TTL_DAYS = 180
      MIN_TTL_DAYS = 30
      SECONDS_PER_DAY = 86_400
      MAX_LIST_LIMIT = 500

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
        query.limit(MAX_LIST_LIMIT).get.map { |snap| normalize(snap.document_id, snap.data) }
      end

      def upsert(fingerprint, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = extract_notice_payload(fingerprint.to_s, data).merge(updated_at: now)
        doc_ref = col("notices").doc(fingerprint.to_s)
        stored = @client.transaction do |tx|
          existing = tx.get(doc_ref)
          existing_data = existing.exists? ? symbolize_keys(existing.data) : {}
          write_payload = merge_upsert_payload(existing_data, payload, now, existing: existing.exists?)
          tx.set(doc_ref, write_payload, merge: true)
          existing_data.merge(write_payload)
        end
        normalize(fingerprint.to_s, stored)
      end

      def update_fields(fingerprint, params)
        updates = filter_mutable_fields(params)
        update_existing(fingerprint, updates, recalculate_ttl: updates.key?(:start_date) || updates.key?(:end_date))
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
          needs_review: data[:needs_review], expires_at: data[:expires_at],
          created_at: data[:created_at], updated_at: data[:updated_at]
        }
      end

      private

      def merge_upsert_payload(existing_data, payload, now, existing:)
        merged = existing_data.merge(payload)
        write_payload = payload.merge(
          created_at: existing_data.fetch(:created_at, now),
          expires_at: compute_expires_at(merged[:end_date] || merged[:start_date], now)
        )
        if existing
          write_payload[:status] = existing_data[:status] if existing_data.key?(:status)
          write_payload[:sync_status] = existing_data[:sync_status] if existing_data.key?(:sync_status)
          write_payload[:cal_event_id] = existing_data[:cal_event_id] if existing_data.key?(:cal_event_id)
        else
          write_payload[:status] ||= "pending"
          write_payload[:sync_status] ||= "unsynced"
        end
        write_payload
      end

      def compute_expires_at(date_str, now)
        return now + (TTL_DAYS * SECONDS_PER_DAY) if date_str.nil? || date_str.to_s.strip.empty?

        parsed = Date.iso8601(date_str.to_s.strip)
        anchor = Time.utc(parsed.year, parsed.month, parsed.day) + (TTL_DAYS * SECONDS_PER_DAY)
        floor = now + (MIN_TTL_DAYS * SECONDS_PER_DAY)
        [anchor, floor].max
      rescue Date::Error, TypeError
        now + (TTL_DAYS * SECONDS_PER_DAY)
      end

      def update_existing(fingerprint, updates, recalculate_ttl: false)
        doc_ref = col("notices").doc(fingerprint.to_s)
        snap = doc_ref.get
        raise NotFoundError, "Notice #{fingerprint} not found" unless snap.exists?

        now = Time.now.utc
        existing_data = symbolize_keys(snap.data)
        payload = updates.merge(updated_at: now)
        if recalculate_ttl
          merged = existing_data.merge(payload)
          payload[:expires_at] = compute_expires_at(merged[:end_date] || merged[:start_date], now)
        end
        doc_ref.update(payload)

        normalize(snap.document_id, existing_data.merge(payload))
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
