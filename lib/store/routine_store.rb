# frozen_string_literal: true

require "date"
require "securerandom"
require_relative "collection_helpers"

module SchoolBell
  module Store
    class RoutineStore
      include CollectionHelpers

      TTL_DAYS = 180
      MIN_TTL_DAYS = 30
      SECONDS_PER_DAY = CollectionHelpers::SECONDS_PER_DAY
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
          expires_at: compute_expires_at(data[:end_date], now, calendar_linked: false)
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

      def delete(fingerprint) # rubocop:disable Naming/PredicateMethod
        doc_ref = col("routines").doc(fingerprint.to_s)
        @client.transaction do |tx|
          snap = tx.get(doc_ref)
          raise NotFoundError, "Routine #{fingerprint} not found" unless snap.exists?

          record = normalize(snap.document_id, snap.data)
          if calendar_linked?(record)
            raise ArgumentError, "Cannot delete a routine linked to Google Calendar; remove it from Calendar first"
          end

          tx.delete(doc_ref)
        end
        true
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
        write_payload = payload.merge(created_at: existing_data.fetch(:created_at, now))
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
        write_payload[:expires_at] = compute_expires_at(
          write_payload[:end_date], now, calendar_linked: calendar_linked?(write_payload)
        )
        write_payload
      end

      def preserve_blank_enrichable_fields!(write_payload, existing_data)
        ENRICHABLE_FIELDS.each do |field|
          incoming = write_payload[field]
          write_payload[field] = existing_data[field] if blank_value?(incoming) && existing_data.key?(field)
        end
      end

      def update_existing(fingerprint, updates, now:)
        doc_ref = col("routines").doc(fingerprint.to_s)
        doc_id, merged = transactional_update(
          doc_ref, updates, now: now, not_found_message: "Routine #{fingerprint} not found"
        ) do |existing_data, payload|
          combined = existing_data.merge(payload)
          payload[:expires_at] = compute_expires_at(
            combined[:end_date], now, calendar_linked: calendar_linked?(combined)
          )
        end
        normalize(doc_id, merged)
      end

      def calendar_linked?(data)
        data[:cal_event_id].to_s.strip != "" && data[:sync_status].to_s != "detached"
      end

      def compute_expires_at(end_date_str, now, calendar_linked:)
        end_str = end_date_str.to_s.strip
        if end_str.empty?
          return nil if calendar_linked

          return now + (TTL_DAYS * SECONDS_PER_DAY)
        end

        parsed = Date.iso8601(end_str)
        anchor = Time.utc(parsed.year, parsed.month, parsed.day) + (TTL_DAYS * SECONDS_PER_DAY)
        floor = now + (MIN_TTL_DAYS * SECONDS_PER_DAY)
        [anchor, floor].max
      rescue Date::Error, TypeError
        calendar_linked ? nil : now + (TTL_DAYS * SECONDS_PER_DAY)
      end
    end
  end
end
