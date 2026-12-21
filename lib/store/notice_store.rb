# frozen_string_literal: true

require "date"
require_relative "collection_helpers"
require_relative "notice/merge_policy"
require_relative "notice/normalizer"
require_relative "notice_store/merge_ops"

module SchoolBell
  module Store
    class NoticeStore
      include CollectionHelpers
      include NoticeStoreMergeOps

      TTL_DAYS = CollectionHelpers::DATE_ANCHORED_TTL_DAYS
      MIN_TTL_DAYS = CollectionHelpers::MIN_TTL_DAYS
      MAX_LIST_LIMIT = 500
      FIREWRITE_BATCH_LIMIT = 500
      MAX_MENTIONS = 5

      MUTABLE_NOTICE_FIELDS = %i[
        title start_date end_date start_time end_time all_day
        year_groups location action_required deadline
      ].freeze
      UPSERTABLE_NOTICE_FIELDS = (MUTABLE_NOTICE_FIELDS + %i[
        status cal_event_id newsletter_sha256 sync_status confidence source_quote section_name needs_review
        details_updated possible_duplicate_of possible_duplicate_title merged_into category likely_routine
        mentions
      ]).freeze
      ENRICHABLE_FIELDS = %i[start_time end_time location action_required deadline section_name].freeze

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def get(fingerprint)
        fetch_record("notices", fingerprint) { |id, data| normalize(id, data) }
      end

      def list(newsletter_sha256: nil, include_merged: false)
        query = col("notices")
        query = query.where(:newsletter_sha256, :==, newsletter_sha256.to_s) if newsletter_sha256
        records = query.limit(MAX_LIST_LIMIT).get.map { |snap| normalize(snap.document_id, snap.data) }
        include_merged ? records : records.reject { |n| n[:status] == "merged" }
      end

      def upsert(fingerprint, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = extract_notice_payload(fingerprint.to_s, data).merge(updated_at: now)
        doc_ref = col("notices").doc(fingerprint.to_s)
        stored = transactional_upsert(doc_ref, payload, now) do |existing_data, base_payload, exists|
          merge_upsert_payload(existing_data, base_payload, now, existing: exists)
        end
        normalize(fingerprint.to_s, stored)
      end

      def update_fields(fingerprint, params)
        updates = filter_mutable_fields(params)
        update_existing(fingerprint, updates, recalculate_ttl: updates.key?(:start_date) || updates.key?(:end_date))
      end

      def update_sync(fingerprint, status: nil, cal_event_id: nil, sync_status: nil, details_updated: :omit)
        updates = { status: status, cal_event_id: cal_event_id, sync_status: sync_status }.compact
        apply_details_updated!(updates, status: status, details_updated: details_updated)
        update_existing(fingerprint, updates)
      end

      def bulk_update_sync(fingerprints, status:, details_updated: :omit, now: Time.now.utc)
        ids = Array(fingerprints).map(&:to_s).uniq.reject(&:empty?)
        return [] if ids.empty?

        updates = { status: status, updated_at: now }
        apply_details_updated!(updates, status: status, details_updated: details_updated)
        refs = ids.map { |id| col("notices").doc(id) }
        refs.each_slice(FIREWRITE_BATCH_LIMIT) do |slice|
          @client.batch do |batch|
            slice.each { |ref| batch.update(ref, updates) }
          end
        end
        @client.get_all(*refs).select(&:exists?).map { |snap| normalize(snap.document_id, snap.data) }
      end

      def flag_possible_duplicate(fingerprint, target_fingerprint:, target_title:)
        update_existing(
          fingerprint,
          {
            possible_duplicate_of: target_fingerprint.to_s,
            possible_duplicate_title: target_title.to_s
          }
        )
      end

      def delete(fingerprint) # rubocop:disable Naming/PredicateMethod
        doc_ref = col("notices").doc(fingerprint.to_s)
        @client.transaction do |tx|
          snap = tx.get(doc_ref)
          raise NotFoundError, "Notice #{fingerprint} not found" unless snap.exists?

          data = symbolize_keys(snap.data)
          raise ArgumentError, "Only skipped notices can be deleted" unless data[:status] == "skipped"
          if calendar_linked?(data)
            raise ArgumentError, "Cannot delete an event linked to Google Calendar; remove it from Calendar first"
          end

          tx.delete(doc_ref)
        end
        true
      end

      def delete_skipped
        snaps = col("notices").where(:status, :==, "skipped").limit(MAX_LIST_LIMIT).get.to_a
        deleted = 0
        snaps.map(&:document_id).uniq.each_slice(FIREWRITE_BATCH_LIMIT) do |ids|
          chunk_deleted = @client.transaction do |tx|
            entries = ids.map do |id|
              doc_ref = col("notices").doc(id)
              [doc_ref, tx.get(doc_ref)]
            end
            entries.count do |doc_ref, current|
              next false unless current.exists?

              data = symbolize_keys(current.data)
              next false unless data[:status] == "skipped"
              next false if calendar_linked?(data)

              tx.delete(doc_ref)
              true
            end
          end
          deleted += chunk_deleted.to_i
        end
        deleted
      end

      def normalize(id, raw)
        Notice::Normalizer.normalize(id, raw)
      end

      private

      def apply_details_updated!(updates, status:, details_updated:)
        if details_updated == :omit
          updates[:details_updated] = false if status == "approved"
        else
          updates[:details_updated] = details_updated
        end
        updates
      end

      def merge_upsert_payload(existing_data, write_payload, now, existing:)
        if existing
          merge_existing_notice_fields!(write_payload, existing_data)
        else
          write_payload[:status] ||= "pending"
          write_payload[:sync_status] ||= "unsynced"
        end
        write_payload[:expires_at] = compute_expires_at(
          write_payload[:end_date] || write_payload[:start_date], now
        )
        write_payload
      end

      def merge_existing_notice_fields!(write_payload, existing_data)
        preserve_existing_fields!(write_payload, existing_data, %i[status sync_status cal_event_id])
        if blank_value?(write_payload[:category]) && !blank_value?(existing_data[:category])
          write_payload[:category] = existing_data[:category]
        end
        Notice::MergePolicy.merge_existing_notice_fields!(write_payload, existing_data)
      end

      def preserve_canonical_fields!(write_payload, existing_data)
        Notice::MergePolicy.preserve_canonical_fields!(write_payload, existing_data)
      end

      def preserve_blank_enrichable_fields!(write_payload, existing_data)
        Notice::MergePolicy.preserve_blank_enrichable_fields!(write_payload, existing_data)
      end

      def preserve_action_required!(write_payload, existing_data, incoming)
        Notice::MergePolicy.preserve_action_required!(write_payload, existing_data, incoming)
      end

      def action_required_changed?(existing_data, incoming)
        Notice::MergePolicy.action_required_changed?(existing_data, incoming)
      end

      def normalize_metadata(data)
        Notice::Normalizer.normalize_metadata(data)
      end

      def normalize_mentions(raw_mentions)
        Notice::Normalizer.normalize_mentions(raw_mentions)
      end

      def update_existing(fingerprint, updates, recalculate_ttl: false)
        doc_ref = col("notices").doc(fingerprint.to_s)
        now = Time.now.utc
        doc_id, merged = transactional_update(
          doc_ref, updates, now: now, not_found_message: "Notice #{fingerprint} not found"
        ) do |existing_data, payload|
          if recalculate_ttl
            combined = existing_data.merge(payload)
            payload[:expires_at] = compute_expires_at(combined[:end_date] || combined[:start_date], now)
          end
        end
        normalize(doc_id, merged)
      end

      def normalize_action_required(value)
        Notice::Normalizer.normalize_action_required(value)
      end

      def action_required_present?(value)
        Notice::Normalizer.action_required_present?(value)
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
