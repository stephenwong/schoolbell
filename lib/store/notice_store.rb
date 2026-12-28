# frozen_string_literal: true

require_relative "../newsletter_provenance"
require_relative "../no_school"
require_relative "../validation_constants"
require_relative "calendar_links"
require_relative "collection_helpers"
require_relative "edited_fields"
require_relative "notice/detail_dates"
require_relative "notice/merge_policy"
require_relative "notice/normalizer"
require_relative "notice/overruled_details"
require_relative "newsletter_reassignment"
require_relative "notice_store/merge_ops"
require_relative "notice_store/prep_ops"
require_relative "notice_store/to_do_ops"

module SchoolBell
  module Store
    class NoticeStore # rubocop:disable Metrics/ClassLength
      include CollectionHelpers
      include CalendarLinks
      include EditedFields
      include NewsletterReassignment
      include NoticeStoreMergeOps
      include NoticeStorePrepOps
      include NoticeStoreToDoOps

      COLLECTION = "notices"
      MAX_LIST_LIMIT = 500
      FIREWRITE_BATCH_LIMIT = 500
      MAX_MERGE_BATCH_SOURCES = 10
      MAX_MENTIONS = ValidationConstants::MAX_MENTIONS

      MUTABLE_NOTICE_FIELDS = %i[
        title start_date end_date start_time end_time all_day
        year_groups location action_required deadline own_action prep_notes no_school
      ].freeze
      # What Google Calendar is given.
      CALENDAR_FIELDS = (MUTABLE_NOTICE_FIELDS - %i[no_school]).freeze
      UPSERTABLE_NOTICE_FIELDS = (MUTABLE_NOTICE_FIELDS + %i[
        status cal_event_id newsletter_sha256 newsletter_sha256s sync_status confidence source_quote section_name
        needs_review
        details_updated possible_duplicate_of possible_duplicate_title merged_into category likely_routine
        mentions edited_fields detail_dates prep_idea prep_idea_used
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

      # Saves what a newsletter says about an event. `issued_on` in the
      # attributes is the date the newsletter prints, if any.
      def upsert(fingerprint, attrs)
        save_mention(fingerprint.to_s, symbolize_keys(attrs))
      end

      # The same, for an event that was merged into another one. It keeps the details
      # that were chosen when they were merged. When those aren't known, it keeps
      # every detail that is already saved. `own` is what the same newsletter says
      # about the kept event itself.
      def fill_blanks(fingerprint, attrs, own: {})
        save_mention(fingerprint.to_s, symbolize_keys(attrs), own: symbolize_keys(own))
      end

      def update_fields(fingerprint, params)
        updates = filter_mutable_fields(params)
        recalculate_ttl = updates.key?(:start_date) || updates.key?(:end_date)
        update_active(fingerprint, updates, recalculate_ttl: recalculate_ttl, by_parent: true)
      end

      # `sent` is the copy that Google Calendar was given, which may be out of
      # date by the time Google answers.
      # rubocop:disable-next Metrics/ParameterLists
      def update_sync(fingerprint, status: nil, cal_event_id: nil, sync_status: nil, details_updated: :omit, sent: nil)
        updates = { status: status, cal_event_id: cal_event_id, sync_status: sync_status }.compact
        apply_details_updated!(updates, status: status, details_updated: details_updated)
        update_active(fingerprint, updates, sent: (sent if cal_event_id))
      end

      # Updates sync metadata for many notices in chunked transactions, each
      # re-reading its documents inside the transaction: missing documents
      # are skipped (never aborting their chunk), and when the opt-in
      # `expected_status:` is given only documents still carrying that
      # status, or one of those, are changed — the rest are returned with their current
      # normalized data so callers cannot render a stale ghost. Returns the
      # current normalized documents for every existing id, in input order.
      # A skip leaves events with a reminder alone. `may_be_linked:` replaces that
      # rule: an event with a calendar entry is changed only if its ID is in `entry`,
      # and one with only a reminder only if it is in `reminder`.
      # rubocop:disable-next Metrics/ParameterLists
      def bulk_update_sync(fingerprints, status:, details_updated: :omit, now: Time.now.utc, expected_status: nil,
                           may_be_linked: nil)
        ids = Array(fingerprints).map(&:to_s).uniq.reject(&:empty?)
        return [] if ids.empty?

        updates = { status: status, updated_at: now }
        apply_details_updated!(updates, status: status, details_updated: details_updated)
        ids.each_slice(FIREWRITE_BATCH_LIMIT).flat_map do |slice_ids|
          bulk_update_chunk(slice_ids, updates, expected_status, may_be_linked)
        end
      end

      # Deduper-sweep-only conditional writes (#15): each applies inside a
      # transaction only when the freshly read notice is still pending and
      # not calendar-linked (a stale cal_event_id with sync_status
      # "detached" does not link it), so sweep decisions taken from a
      # stale snapshot cannot clobber a concurrently approved/merged or
      # synced notice. Returns the normalized notice when the write was
      # applied, nil when the predicate rejected it or the notice no
      # longer exists — callers should count only non-nil results.
      # `compared` works as it does in merge_into.
      def skip_if_pending_unlinked(fingerprint, compared: nil)
        conditional_notice_update(fingerprint, { status: "skipped" }, compared: compared)
      end

      def flag_possible_duplicate_if_pending_unlinked(fingerprint, target_fingerprint:, target_title:, compared: nil)
        conditional_notice_update(
          fingerprint,
          {
            possible_duplicate_of: target_fingerprint.to_s,
            possible_duplicate_title: target_title.to_s
          },
          compared: compared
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
          if FieldLookup.reminder?(data)
            raise ReminderError, "This event has a reminder in Google Calendar. Remove the reminder first."
          end

          tx.delete(doc_ref)
        end
        clear_duplicates_of([fingerprint.to_s])
        true
      end

      def delete_skipped(fingerprints: nil)
        slices = skipped_ids_for_delete(fingerprints).uniq.each_slice(FIREWRITE_BATCH_LIMIT)
        deleted_ids = slices.flat_map { |slice_ids| delete_skipped_chunk(slice_ids) }
        clear_duplicates_of(deleted_ids)
        deleted_ids.size
      end

      def normalize(id, raw)
        Notice::Normalizer.normalize(id, raw)
      end

      private

      def reassignable_records
        list(include_merged: true)
      end

      # The mark goes once Google Calendar has the new details.
      def apply_details_updated!(updates, status:, details_updated:)
        updates[:needs_review] = false if status == "approved"
        if details_updated != :omit
          updates[:details_updated] = details_updated
        elsif updates[:cal_event_id]
          updates[:details_updated] = false
        end
        updates
      end

      def save_mention(fingerprint, data, own: {})
        now = Time.now.utc
        @client.transaction do |tx|
          id, doc_ref, saved = read_kept_event(tx, fingerprint)
          existing_data = saved || {}
          payload = extract_notice_payload(id, data).merge(
            updated_at: now, created_at: existing_data.fetch(:created_at, now)
          )
          merged = saved && id != fingerprint
          overruled = overruled_on_the_way(tx, fingerprint, id) if merged
          payload = payload.except(*NO_DUPLICATE.keys) if payload[:possible_duplicate_of] == id
          payload = Notice::OverruledDetails.without(payload, existing_data, overruled, own) if merged
          payload =
            if merged && overruled.nil?
              fill_blanks_payload(existing_data, payload, now)
            else
              merge_upsert_payload(existing_data, payload, now, existing: !saved.nil?)
            end
          tx.set(doc_ref, payload, merge: true)
          normalize(id, existing_data.merge(payload))
        end
      end

      def merge_upsert_payload(existing_data, write_payload, now, existing:)
        if existing
          merge_existing_notice_fields!(write_payload, existing_data)
        else
          write_payload[:status] ||= "pending"
          write_payload[:sync_status] ||= "unsynced"
          shas = NewsletterProvenance.shas(
            write_payload[:newsletter_sha256], write_payload[:newsletter_sha256s], write_payload[:mentions]
          )
          write_payload[:newsletter_sha256s] = shas unless shas.empty?
        end
        recalculate_notice_ttl!(write_payload, write_payload, now)
        write_payload
      end

      def fill_blanks_payload(existing_data, mention, now)
        payload = Notice::MergePolicy.fill_blanks(mention, existing_data, now)
        payload.merge!(PrepDetails.combined_idea(existing_data, mention))
        recalculate_notice_ttl!(payload, existing_data.merge(payload), now)
        payload
      end

      def merge_existing_notice_fields!(write_payload, existing_data)
        preserve_existing_fields!(write_payload, existing_data, %i[status sync_status cal_event_id])
        keep_idea!(write_payload, existing_data)
        current = Notice::DetailDates.without_outdated(write_payload, existing_data)
        write_payload.replace(Notice::MergePolicy.with_edits(current, existing_data))
        if blank_value?(write_payload[:category]) && !blank_value?(existing_data[:category])
          write_payload[:category] = existing_data[:category]
        end
        Notice::MergePolicy.merge_existing_notice_fields!(write_payload, existing_data)
        return if blank_value?(existing_data[:newsletter_sha256])

        write_payload[:newsletter_sha256] = existing_data[:newsletter_sha256]
      end

      # A scan only fills a blank suggestion, however it words it, and never says
      # whether a parent used it.
      def keep_idea!(write_payload, existing_data)
        write_payload.delete(:prep_idea_used)
        write_payload.delete(:prep_idea) unless blank_value?(existing_data[:prep_idea]) &&
                                                !blank_value?(write_payload[:prep_idea])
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
          entries.filter_map do |doc_ref, current|
            next unless current.exists?

            data = symbolize_keys(current.data)
            next unless data[:status] == "skipped"
            next if calendar_linked?(data) || FieldLookup.reminder?(data)

            tx.delete(doc_ref)
            current.document_id
          end
        end
      end

      # Otherwise the "Possible duplicate" badge stays until its Merge button is
      # pressed. The delete has been saved by now, so an error here isn't shown.
      def clear_duplicates_of(deleted_ids)
        return if deleted_ids.empty?

        list.each do |notice|
          next unless deleted_ids.include?(notice[:possible_duplicate_of])

          conditional_transactional_update(
            col(COLLECTION).doc(notice[:fingerprint]), NO_DUPLICATE,
            now: Time.now.utc, not_found_message: "Notice #{notice[:fingerprint]} not found"
          ) { |saved| saved[:possible_duplicate_of] == notice[:possible_duplicate_of] }
        rescue NotFoundError
          next
        end
      rescue StandardError
        nil
      end

      # For the store's own bookkeeping, which covers merged events too.
      def update_existing(fingerprint, updates, &)
        id, saved = transactional_update(
          col(COLLECTION).doc(fingerprint.to_s), updates,
          now: Time.now.utc, not_found_message: "Notice #{fingerprint} not found", &
        )
        normalize(id, saved)
      end

      def update_active(fingerprint, updates, recalculate_ttl: false, by_parent: false, sent: nil)
        now = Time.now.utc
        @client.transaction do |tx|
          id, doc_ref, existing_data = read_event_to_update(tx, fingerprint.to_s, link: sent && updates[:cal_event_id])
          payload = updates.merge(updated_at: now)
          payload = PrepDetails.parent_change(existing_data, payload) if by_parent
          combined = apply_edit_guards!(payload, existing_data)
          note_edits!(payload, existing_data, MUTABLE_NOTICE_FIELDS) if by_parent
          recalculate_notice_ttl!(payload, combined, now) if recalculate_ttl
          payload[:no_school] = NoSchool.answer_once_added(existing_data.merge(payload)) if updates[:cal_event_id]
          payload[:details_updated] = true if sent && changed_since?(sent, existing_data)
          tx.update(doc_ref, payload)
          normalize(id, existing_data.merge(payload))
        end
      end

      # The event, or the one it was merged into. No data when it's new.
      def read_kept_event(transaction, id)
        doc_ref = col(COLLECTION).doc(id)
        snap = transaction.get(doc_ref)
        data = symbolize_keys(snap.data) if snap.exists?
        kept_id = merged_next_id(data) if data
        return [id, doc_ref, data] unless kept_id

        walk_merge_target(kept_id, visited: { id => true }, not_found_message: lambda(&:to_s)) do |_id, ref|
          transaction.get(ref)
        end
      rescue ArgumentError, NotFoundError
        [id, doc_ref, data]
      end

      # A merged event takes no more changes, except a calendar link that arrives
      # late, which belongs on the event that was kept. If that one has another
      # link, the merged event comes back, so that neither calendar entry is lost.
      def read_event_to_update(transaction, fingerprint, link:)
        id, doc_ref, data = read_kept_event(transaction, fingerprint)
        merged = data && (id != fingerprint || data[:status] == "merged")
        raise NotFoundError, "Notice #{fingerprint} not found" if data.nil? || (merged && !link)
        return [id, doc_ref, data] if id == fingerprint || !calendar_linked?(data) || data[:cal_event_id] == link

        own_ref = col(COLLECTION).doc(fingerprint)
        [fingerprint, own_ref, symbolize_keys(transaction.get(own_ref).data)]
      end

      def changed_since?(sent, existing_data)
        current = normalize(sent[:fingerprint], existing_data)
        PrepDetails.line(sent) != PrepDetails.line(current) ||
          CALENDAR_FIELDS.any? { |field| comparable(sent[field]) != comparable(current[field]) }
      end

      def recalculate_notice_ttl!(dest, state, now)
        dest[:expires_at] = compute_expires_at(
          last_date(state), now,
          calendar_linked: calendar_linked?(state)
        )
      end

      def last_date(data) = data[:end_date] || data[:start_date]

      def apply_edit_guards!(payload, base)
        guard_action_required_text!(payload, base)
        combined = base.merge(payload)
        clamp_inverted_date_range!(payload, combined)
        Notice::MergePolicy.drop_end_before_start!(payload, combined)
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

      def bulk_update_chunk(ids, updates, expected_status, may_be_linked)
        @client.transaction do |tx|
          ids.filter_map do |id|
            doc_ref = col(COLLECTION).doc(id)
            snap = tx.get(doc_ref)
            next nil unless snap.exists?

            existing_data = symbolize_keys(snap.data)
            unexpected = expected_status && !Array(expected_status).include?(existing_data[:status])
            if unexpected || kept_in_bulk?(id, existing_data, updates, may_be_linked)
              normalize(snap.document_id, existing_data)
            else
              tx.update(doc_ref, updates)
              normalize(snap.document_id, existing_data.merge(updates))
            end
          end
        end
      end

      def kept_in_bulk?(id, saved, updates, may_be_linked)
        return updates[:status] == "skipped" && FieldLookup.reminder?(saved) if may_be_linked.nil?

        kind = calendar_linked?(saved) ? :entry : :reminder
        FieldLookup.in_calendar?(saved) && !may_be_linked.fetch(kind).include?(id)
      end

      def conditional_notice_update(fingerprint, updates, compared:)
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
        result = conditional_transactional_update(
          doc_ref, updates, now: Time.now.utc, not_found_message: "Notice #{fingerprint} not found"
        ) do |data|
          next false unless pending_unlinked?(data)
          next false if updates[:status] == "skipped" && (FieldLookup.reminder?(data) || NoSchool.counts?(data))

          assert_unchanged!([compared].compact, { fingerprint.to_s => data })
          true
        end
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
        { fingerprint: fingerprint, detail_dates: Notice::DetailDates.given_by(data, data[:issued_on]) }
          .merge(data.slice(*UPSERTABLE_NOTICE_FIELDS))
      end
    end
  end
end
