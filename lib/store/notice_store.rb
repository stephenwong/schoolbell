# frozen_string_literal: true

require_relative "../validation_constants"
require_relative "collection_helpers"
require_relative "notice/merge_policy"
require_relative "notice/normalizer"
require_relative "notice_store/merge_ops"

module SchoolBell
  module Store
    class NoticeStore # rubocop:disable Metrics/ClassLength
      include CollectionHelpers
      include NoticeStoreMergeOps

      COLLECTION = "notices"
      MAX_LIST_LIMIT = 500
      FIREWRITE_BATCH_LIMIT = 500
      MAX_MERGE_BATCH_SOURCES = 10
      MAX_MENTIONS = ValidationConstants::MAX_MENTIONS

      MUTABLE_NOTICE_FIELDS = %i[
        title start_date end_date start_time end_time all_day
        year_groups location action_required deadline
      ].freeze
      UPSERTABLE_NOTICE_FIELDS = (MUTABLE_NOTICE_FIELDS + %i[
        status cal_event_id newsletter_sha256 newsletter_sha256s sync_status confidence source_quote section_name
        needs_review
        details_updated possible_duplicate_of possible_duplicate_title merged_into category likely_routine
        mentions
      ]).freeze
      ENRICHABLE_FIELDS = Notice::MergePolicy::ENRICHABLE_FIELDS

      def get(fingerprint)
        fetch_record(COLLECTION, fingerprint) { |id, data| normalize(id, data) }
      end

      def list(newsletter_sha256: nil, include_merged: false)
        records = fetch_all_pages(COLLECTION, page_size: MAX_LIST_LIMIT)
                  .map { |snap| normalize(snap.document_id, snap.data) }
        records = records.select { |n| n[:newsletter_sha256] == newsletter_sha256.to_s } if newsletter_sha256
        include_merged ? records : records.reject { |n| n[:status] == "merged" }
      end

      def upsert(fingerprint, attrs)
        data = symbolize_keys(attrs)
        now = Time.now.utc
        payload = extract_notice_payload(fingerprint.to_s, data).merge(updated_at: now)
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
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

      # Updates sync metadata for many notices in chunked transactions, each
      # re-reading its documents inside the transaction: missing documents
      # are skipped (never aborting their chunk), and when the opt-in
      # `expected_status:` is given only documents still carrying that
      # status are changed — the rest are returned with their current
      # normalized data so callers cannot render a stale ghost. Returns the
      # current normalized documents for every existing id, in input order.
      def bulk_update_sync(fingerprints, status:, details_updated: :omit, now: Time.now.utc, expected_status: nil)
        ids = Array(fingerprints).map(&:to_s).uniq.reject(&:empty?)
        return [] if ids.empty?

        updates = { status: status, updated_at: now }
        apply_details_updated!(updates, status: status, details_updated: details_updated)
        ids.each_slice(FIREWRITE_BATCH_LIMIT).flat_map do |slice_ids|
          bulk_update_chunk(slice_ids, updates, expected_status)
        end
      end

      # Reconciliation-only (BL-025/BL-027): move attribution for every
      # notice stamped with +from_sha256+ — as primary, inside
      # newsletter_sha256s, or inside mentions (merged included) — to
      # +to_sha256+, changing no other field. Goes through update_existing
      # directly because update_fields filters newsletter_sha256 out of
      # its mutable allowlist and upsert preserves the existing SHA by
      # design.
      def reassign_newsletter_sha256(from_sha256:, to_sha256:)
        from = from_sha256.to_s
        to = to_sha256.to_s
        return 0 if from.empty? || to.empty? || from == to

        count = 0
        list(include_merged: true).each do |record|
          updates = newsletter_reassign_updates(record, from, to)
          next unless updates

          update_existing(record[:fingerprint], updates)
          count += 1
        end
        count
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

      # Deduper-sweep-only conditional writes (#15): each applies inside a
      # transaction only when the freshly read notice is still pending and
      # not calendar-linked (a stale cal_event_id with sync_status
      # "detached" does not link it), so sweep decisions taken from a
      # stale snapshot cannot clobber a concurrently approved/merged or
      # synced notice. Returns the normalized notice when the write was
      # applied, nil when the predicate rejected it or the notice no
      # longer exists — callers should count only non-nil results.
      def skip_if_pending_unlinked(fingerprint)
        conditional_notice_update(fingerprint, { status: "skipped" })
      end

      def flag_possible_duplicate_if_pending_unlinked(fingerprint, target_fingerprint:, target_title:)
        conditional_notice_update(
          fingerprint,
          {
            possible_duplicate_of: target_fingerprint.to_s,
            possible_duplicate_title: target_title.to_s
          }
        )
      end

      def delete(fingerprint) # rubocop:disable Naming/PredicateMethod
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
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

      def delete_skipped(fingerprints: nil)
        deleted = 0
        skipped_ids_for_delete(fingerprints).uniq.each_slice(FIREWRITE_BATCH_LIMIT) do |slice_ids|
          deleted += delete_skipped_chunk(slice_ids).to_i
        end
        deleted
      end

      def normalize(id, raw)
        Notice::Normalizer.normalize(id, raw)
      end

      private

      # Minimal rewrite moving +from+ to +to+ in whichever provenance
      # fields carry it, or nil when the record never references +from+.
      # newsletter_sha256s keeps its order (primary first) with the first
      # occurrence of +to+ retained on dedup.
      def newsletter_reassign_updates(record, from, to)
        shas = Array(record[:newsletter_sha256s])
        mentions = Array(record[:mentions])
        primary_match = record[:newsletter_sha256].to_s == from
        sha_match = shas.include?(from)
        mention_match = mentions.any? { |m| m[:newsletter_sha256].to_s == from }
        return nil unless primary_match || sha_match || mention_match

        updates = {}
        updates[:newsletter_sha256] = to if primary_match
        updates[:newsletter_sha256s] = shas.map { |sha| sha == from ? to : sha }.uniq if sha_match
        if mention_match
          updates[:mentions] = mentions.map do |mention|
            mention[:newsletter_sha256].to_s == from ? mention.merge(newsletter_sha256: to) : mention
          end
        end
        updates
      end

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
          shas = Notice::Normalizer.normalize_newsletter_sha256s(
            write_payload[:newsletter_sha256], write_payload[:newsletter_sha256s], write_payload[:mentions]
          )
          write_payload[:newsletter_sha256s] = shas unless shas.empty?
        end
        recalculate_notice_ttl!(write_payload, write_payload, now)
        write_payload
      end

      def merge_existing_notice_fields!(write_payload, existing_data)
        preserve_existing_fields!(write_payload, existing_data, %i[status sync_status cal_event_id])
        if blank_value?(write_payload[:category]) && !blank_value?(existing_data[:category])
          write_payload[:category] = existing_data[:category]
        end
        Notice::MergePolicy.merge_existing_notice_fields!(write_payload, existing_data)
        return if blank_value?(existing_data[:newsletter_sha256])

        write_payload[:newsletter_sha256] = existing_data[:newsletter_sha256]
      end

      def skipped_ids_for_delete(fingerprints)
        return Array(fingerprints).map(&:to_s).reject(&:empty?) unless fingerprints.nil?

        col(COLLECTION).where(:status, :==, "skipped").limit(MAX_LIST_LIMIT).get.to_a.map(&:document_id)
      end

      def delete_skipped_chunk(slice_ids)
        @client.transaction do |tx|
          entries = slice_ids.map do |id|
            doc_ref = col(COLLECTION).doc(id)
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
      end

      def update_existing(fingerprint, updates, recalculate_ttl: false)
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
        now = Time.now.utc
        doc_id, merged = transactional_update(
          doc_ref, updates, now: now, not_found_message: "Notice #{fingerprint} not found"
        ) do |existing_data, payload|
          combined = apply_edit_guards!(payload, existing_data)
          recalculate_notice_ttl!(payload, combined, now) if recalculate_ttl
        end
        normalize(doc_id, merged)
      end

      def recalculate_notice_ttl!(dest, state, now)
        dest[:expires_at] = compute_expires_at(
          state[:end_date] || state[:start_date], now,
          calendar_linked: calendar_linked?(state)
        )
      end

      def apply_edit_guards!(payload, base)
        guard_action_required_text!(payload, base)
        combined = base.merge(payload)
        clamp_inverted_date_range!(payload, combined)
        base.merge(payload)
      end

      # Edit-save guard (#37): a submitted boolean true must not downgrade
      # stored action_required text. Deliberate clears (false) and legacy
      # boolean true are untouched.
      def guard_action_required_text!(payload, existing_data)
        existing = existing_data[:action_required]
        return payload unless payload[:action_required] == true &&
                              Notice::Normalizer.text_action_required?(existing)

        payload[:action_required] = existing
        payload
      end

      # Combined-state date clamp (#20): when the merged existing + update
      # dates form an inverted range, clear end_date in the payload (and the
      # caller's combined hash) so no inverted range is ever persisted.
      def clamp_inverted_date_range!(payload, combined)
        start_date = combined[:start_date].to_s.strip
        end_date = combined[:end_date].to_s.strip
        return payload if start_date.empty? || end_date.empty? || end_date >= start_date

        payload[:end_date] = nil
        combined[:end_date] = nil
        payload
      end

      def bulk_update_chunk(ids, updates, expected_status)
        @client.transaction do |tx|
          ids.filter_map do |id|
            doc_ref = col(COLLECTION).doc(id)
            snap = tx.get(doc_ref)
            next nil unless snap.exists?

            existing_data = symbolize_keys(snap.data)
            if expected_status && existing_data[:status] != expected_status
              normalize(snap.document_id, existing_data)
            else
              tx.update(doc_ref, updates)
              normalize(snap.document_id, existing_data.merge(updates))
            end
          end
        end
      end

      def conditional_notice_update(fingerprint, updates)
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
        result = conditional_transactional_update(
          doc_ref, updates, now: Time.now.utc, not_found_message: "Notice #{fingerprint} not found"
        ) { |data| pending_unlinked?(data) }
        result && normalize(result[0], result[1])
      rescue NotFoundError
        nil
      end

      def pending_unlinked?(data)
        data[:status] == "pending" && !calendar_linked?(data)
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
