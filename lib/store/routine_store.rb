# frozen_string_literal: true

require "securerandom"
require_relative "../validation_constants"
require_relative "collection_helpers"
require_relative "notice/normalizer"

module SchoolBell
  module Store
    class RoutineStore
      include CollectionHelpers

      COLLECTION = "routines"
      MAX_LIST_LIMIT = 500
      DEFAULT_REMINDER_TIME = ValidationConstants::DEFAULT_REMINDER_TIME

      MUTABLE_ROUTINE_FIELDS = %i[
        title year_groups days_of_week effective_label start_date end_date reminder_time
      ].freeze
      UPSERTABLE_ROUTINE_FIELDS = (MUTABLE_ROUTINE_FIELDS + %i[
        status cal_event_id sync_status source newsletter_sha256 newsletter_sha256s source_quote confidence
        needs_review
      ]).freeze
      ENRICHABLE_FIELDS = %i[effective_label start_date end_date].freeze

      def get(fingerprint)
        fetch_record(COLLECTION, fingerprint) { |id, data| normalize(id, data) }
      end

      def list(newsletter_sha256: nil)
        records = fetch_all_pages(COLLECTION, page_size: MAX_LIST_LIMIT)
                  .map { |snap| normalize(snap.document_id, snap.data) }
        return records unless newsletter_sha256

        records.select { |r| r[:newsletter_sha256] == newsletter_sha256.to_s }
      end

      def upsert(fingerprint, attrs, now: Time.now.utc)
        data = symbolize_keys(attrs)
        id = fingerprint.to_s
        payload = build_routine_payload(data, id: id, now: now, source: "extracted", force_state: false)
        doc_ref = col(COLLECTION).doc(id)
        stored = transactional_upsert(doc_ref, payload, now) do |existing_data, base_payload, exists|
          merge_upsert_payload(existing_data, base_payload, now, existing: exists)
        end
        normalize(id, stored)
      end

      def create(attrs, now: Time.now.utc)
        data = symbolize_keys(attrs)
        id = SecureRandom.hex(32)
        payload = build_routine_payload(data, id: id, now: now, source: "manual", force_state: true)
        apply_routine_ttl!(payload, data[:end_date], now, calendar_linked: false)
        col(COLLECTION).doc(id).set(payload)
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
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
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

      # Reconciliation-only (BL-025/BL-027): move attribution for every
      # routine stamped with +from_sha256+ — as primary or anywhere inside
      # newsletter_sha256s — to +to_sha256+, changing no other field
      # (update_existing recomputes expires_at from the unchanged end_date).
      # Goes through update_existing directly because update_fields slices
      # to mutable fields only and upsert preserves the existing SHA.
      def reassign_newsletter_sha256(from_sha256:, to_sha256:)
        from = from_sha256.to_s
        to = to_sha256.to_s
        return 0 if from.empty? || to.empty? || from == to

        count = 0
        list.each do |record|
          updates = newsletter_reassign_updates(record, from, to)
          next unless updates

          update_existing(record[:fingerprint], updates, now: Time.now.utc)
          count += 1
        end
        count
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
          newsletter_sha256s: normalize_newsletter_sha256s(data[:newsletter_sha256], data[:newsletter_sha256s]),
          source_quote: data[:source_quote],
          confidence: data[:confidence],
          needs_review: data[:needs_review],
          expires_at: data[:expires_at],
          created_at: data[:created_at],
          updated_at: data[:updated_at]
        }
      end

      private

      # BL-027: routines share the notice normalizer's provenance rules
      # (ordered, deduplicated, primary first, MAX_NEWSLETTER_SHA256S cap).
      def normalize_newsletter_sha256s(primary_sha, raw_shas)
        Notice::Normalizer.normalize_newsletter_sha256s(primary_sha, raw_shas)
      end

      # Minimal rewrite moving +from+ to +to+ in whichever provenance
      # fields carry it, or nil when the record never references +from+.
      def newsletter_reassign_updates(record, from, to)
        shas = Array(record[:newsletter_sha256s])
        primary_match = record[:newsletter_sha256].to_s == from
        sha_match = shas.include?(from)
        return nil unless primary_match || sha_match

        updates = {}
        updates[:newsletter_sha256] = to if primary_match
        updates[:newsletter_sha256s] = shas.map { |sha| sha == from ? to : sha }.uniq if sha_match
        updates
      end

      def build_routine_payload(data, id:, now:, source:, force_state:)
        payload = { fingerprint: id }.merge(data.slice(*UPSERTABLE_ROUTINE_FIELDS)).merge(updated_at: now)
        return payload unless force_state

        payload.merge(routine_state_defaults(source: source)).merge(
          reminder_time: data[:reminder_time] || DEFAULT_REMINDER_TIME,
          cal_event_id: nil,
          created_at: now
        )
      end

      def routine_state_defaults(source:)
        {
          status: "pending",
          sync_status: "unsynced",
          reminder_time: DEFAULT_REMINDER_TIME,
          source: source
        }
      end

      def apply_routine_ttl!(payload, date, now, calendar_linked:)
        payload[:expires_at] = compute_expires_at(date, now, calendar_linked: calendar_linked)
      end

      def merge_upsert_payload(existing_data, write_payload, now, existing:)
        if existing
          preserve_existing_fields!(write_payload, existing_data, %i[status sync_status cal_event_id])
          incoming_sha = write_payload[:newsletter_sha256]
          incoming_shas = Array(write_payload[:newsletter_sha256s])
          unless blank_value?(existing_data[:newsletter_sha256])
            write_payload[:newsletter_sha256] = existing_data[:newsletter_sha256]
          end
          write_payload[:newsletter_sha256s] = normalize_newsletter_sha256s(
            write_payload[:newsletter_sha256],
            [*Array(existing_data[:newsletter_sha256s]), incoming_sha, *incoming_shas]
          )
          preserve_blank_enrichable_fields!(write_payload, existing_data)
        else
          routine_state_defaults(source: "extracted").each do |field, value|
            write_payload[field] ||= value
          end
          write_payload[:newsletter_sha256s] = normalize_newsletter_sha256s(
            write_payload[:newsletter_sha256], write_payload[:newsletter_sha256s]
          )
        end
        apply_routine_ttl!(
          write_payload, write_payload[:end_date], now, calendar_linked: calendar_linked?(write_payload)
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
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
        doc_id, merged = transactional_update(
          doc_ref, updates, now: now, not_found_message: "Routine #{fingerprint} not found"
        ) do |existing_data, payload|
          combined = existing_data.merge(payload)
          apply_routine_ttl!(payload, combined[:end_date], now, calendar_linked: calendar_linked?(combined))
        end
        normalize(doc_id, merged)
      end
    end
  end
end
