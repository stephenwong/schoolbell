# frozen_string_literal: true

require "securerandom"
require_relative "collection_helpers"

module SchoolBell
  module Store
    class RoutineStore
      include CollectionHelpers

      TTL_DAYS = 180
      SECONDS_PER_DAY = 86_400
      MAX_LIST_LIMIT = 500
      DEFAULT_REMINDER_TIME = "07:00"

      MUTABLE_ROUTINE_FIELDS = %i[
        title year_groups days_of_week effective_label start_date end_date reminder_time
      ].freeze
      UPSERTABLE_ROUTINE_FIELDS = (MUTABLE_ROUTINE_FIELDS + %i[
        status cal_event_id sync_status source newsletter_sha256 source_quote confidence needs_review
      ]).freeze
      ENRICHABLE_FIELDS = %i[effective_label start_date end_date].freeze

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def get(fingerprint)
        fetch_record("routines", fingerprint) { |id, data| normalize(id, data) }
      end

      def list(newsletter_sha256: nil)
        query = col("routines")
        query = query.where(:newsletter_sha256, :==, newsletter_sha256.to_s) if newsletter_sha256
        query.limit(MAX_LIST_LIMIT).get.map { |snap| normalize(snap.document_id, snap.data) }
      end

      def upsert(fingerprint, attrs, now: Time.now.utc)
        data = symbolize_keys(attrs)
        id = fingerprint.to_s
        payload = { fingerprint: id }.merge(data.slice(*UPSERTABLE_ROUTINE_FIELDS)).merge(updated_at: now)
        doc_ref = col("routines").doc(id)
        stored = @client.transaction do |tx|
          existing = tx.get(doc_ref)
          existing_data = existing.exists? ? symbolize_keys(existing.data) : {}
          write_payload = merge_upsert_payload(existing_data, payload, now, existing: existing.exists?)
          tx.set(doc_ref, write_payload, merge: true)
          existing_data.merge(write_payload)
        end
        normalize(id, stored)
      end

      def create(attrs, now: Time.now.utc)
        data = symbolize_keys(attrs)
        id = SecureRandom.hex(32)
        payload = data.slice(*UPSERTABLE_ROUTINE_FIELDS).merge(
          fingerprint: id,
          source: "manual",
          status: "pending",
          sync_status: "unsynced",
          reminder_time: data[:reminder_time] || DEFAULT_REMINDER_TIME,
          created_at: now,
          updated_at: now,
          expires_at: now + (TTL_DAYS * SECONDS_PER_DAY)
        )
        col("routines").doc(id).set(payload)
        normalize(id, payload)
      end

      def update_fields(fingerprint, attrs, now: Time.now.utc)
        updates = symbolize_keys(attrs).slice(*MUTABLE_ROUTINE_FIELDS)
        update_existing(fingerprint, updates, now: now)
      end

      def update_sync(fingerprint, status: nil, cal_event_id: nil, sync_status: nil, now: Time.now.utc)
        updates = { status: status, cal_event_id: cal_event_id, sync_status: sync_status }.compact
        update_existing(fingerprint, updates, now: now)
      end

      def delete(fingerprint)
        col("routines").doc(fingerprint.to_s).delete
      end

      def normalize(id, raw)
        data = symbolize_keys(raw)
        {
          fingerprint: id,
          title: data[:title],
          year_groups: Array(data[:year_groups]),
          days_of_week: Array(data[:days_of_week]),
          effective_label: data[:effective_label],
          start_date: data[:start_date],
          end_date: data[:end_date],
          reminder_time: data[:reminder_time] || DEFAULT_REMINDER_TIME,
          source: data[:source] || "extracted",
          status: data[:status] || "pending",
          cal_event_id: data[:cal_event_id],
          sync_status: data[:sync_status] || "unsynced",
          newsletter_sha256: data[:newsletter_sha256],
          source_quote: data[:source_quote],
          confidence: data[:confidence],
          needs_review: data[:needs_review],
          expires_at: data[:expires_at],
          created_at: data[:created_at],
          updated_at: data[:updated_at]
        }
      end

      private

      def merge_upsert_payload(existing_data, payload, now, existing:)
        write_payload = payload.merge(
          created_at: existing_data.fetch(:created_at, now),
          expires_at: now + (TTL_DAYS * SECONDS_PER_DAY)
        )
        if existing
          write_payload[:status] = existing_data[:status] if existing_data.key?(:status)
          write_payload[:sync_status] = existing_data[:sync_status] if existing_data.key?(:sync_status)
          write_payload[:cal_event_id] = existing_data[:cal_event_id] if existing_data.key?(:cal_event_id)
          preserve_blank_enrichable_fields!(write_payload, existing_data)
        else
          write_payload[:status] ||= "pending"
          write_payload[:sync_status] ||= "unsynced"
          write_payload[:reminder_time] ||= DEFAULT_REMINDER_TIME
          write_payload[:source] ||= "extracted"
        end
        write_payload
      end

      def preserve_blank_enrichable_fields!(write_payload, existing_data)
        ENRICHABLE_FIELDS.each do |field|
          incoming = write_payload[field]
          if (incoming.nil? || (incoming.is_a?(String) && incoming.strip.empty?)) && existing_data.key?(field)
            write_payload[field] = existing_data[field]
          end
        end
      end

      def update_existing(fingerprint, updates, now:)
        doc_ref = col("routines").doc(fingerprint.to_s)
        @client.transaction do |tx|
          snap = tx.get(doc_ref)
          raise NotFoundError, "Routine #{fingerprint} not found" unless snap.exists?

          existing_data = symbolize_keys(snap.data)
          payload = updates.merge(updated_at: now)
          tx.update(doc_ref, payload)
          normalize(snap.document_id, existing_data.merge(payload))
        end
      end
    end
  end
end
