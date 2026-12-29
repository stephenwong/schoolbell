# frozen_string_literal: true

require "securerandom"
require_relative "../newsletter_provenance"
require_relative "../routine_days"
require_relative "../validation_constants"
require_relative "calendar_links"
require_relative "collection_helpers"
require_relative "newsletter_reassignment"
require_relative "routine_store/merge_policy"

module SchoolBell
  module Store
    class RoutineStore
      include CollectionHelpers
      include CalendarLinks
      include MergePolicy
      include NewsletterReassignment

      COLLECTION = "routines"
      MAX_LIST_LIMIT = 500
      DEFAULT_REMINDER_TIME = ValidationConstants::DEFAULT_REMINDER_TIME

      MUTABLE_ROUTINE_FIELDS = %i[
        title year_groups days_of_week effective_label start_date end_date reminder_time evening_time
        runs_without_school repeats month_week fortnight_from
      ].freeze
      UPSERTABLE_ROUTINE_FIELDS = (MUTABLE_ROUTINE_FIELDS + %i[
        status cal_event_id sync_status source newsletter_sha256 newsletter_sha256s source_quote confidence
        needs_review edited_fields issued_on calendar_copy
      ]).freeze
      CALENDAR_COPY_FIELDS = %i[
        days_of_week start_date end_date reminder_time evening_time skip_dates covered_until
        repeats month_week fortnight_from
      ].freeze

      # What Google Calendar was given, to notice when it is out of date (BL-037).
      def self.calendar_copy(sent) = sent.slice(*CALENDAR_COPY_FIELDS)

      def get(fingerprint)
        fetch_record(COLLECTION, fingerprint) { |id, data| normalize(id, data) }
      end

      def list(newsletter_sha256: nil)
        records = fetch_all_pages(COLLECTION, page_size: MAX_LIST_LIMIT)
                  .map { |snap| normalize(snap.document_id, snap.data) }
        return records unless newsletter_sha256

        records.select { |r| r[:newsletter_sha256] == newsletter_sha256.to_s }
      end

      # Give a block to check the routine as it would be saved. Nothing is saved, and
      # nil comes back, if the block refuses it. The same goes for a reminder with no
      # days of its own, when the routine it repeats was deleted during the scan.
      # `keep_days` keeps the saved days, unless this is for a later term.
      def upsert(fingerprint, attrs, keep_days: false, now: Time.now.utc)
        data = symbolize_keys(attrs)
        id = fingerprint.to_s
        payload = build_routine_payload(data, id: id, now: now, source: "extracted", force_state: false)
        doc_ref = col(COLLECTION).doc(id)
        stored = transactional_upsert(doc_ref, payload, now) do |existing_data, base_payload, exists|
          next if !exists && Array(base_payload[:days_of_week]).empty?

          merged = merge_upsert_payload(existing_data, base_payload, now, existing: exists, keep_days: keep_days)
          merged unless block_given? && !yield(normalize(id, existing_data.merge(merged)))
        end
        normalize(id, stored) if stored
      end

      def create(attrs, now: Time.now.utc)
        data = symbolize_keys(attrs)
        id = SecureRandom.hex(32)
        payload = build_routine_payload(data, id: id, now: now, source: "manual", force_state: true)
        apply_routine_ttl!(payload, data[:end_date], now, calendar_linked: false)
        note_edits!(payload, {}, MUTABLE_ROUTINE_FIELDS)
        col(COLLECTION).doc(id).set(payload)
        normalize(id, payload)
      end

      # `filled_in` names the fields that the app worked out and no parent chose, so a
      # later newsletter may still change them.
      def update_fields(fingerprint, attrs, filled_in: [], now: Time.now.utc)
        updates = symbolize_keys(attrs).slice(*MUTABLE_ROUTINE_FIELDS)
        update_existing(fingerprint, updates, now: now, by_parent: MUTABLE_ROUTINE_FIELDS - filled_in.map(&:to_sym))
      end

      # `sent` is the copy that Google Calendar was given. If a newsletter changed
      # the days or dates before Google answered, the routine needs adding again.
      # rubocop:disable-next Metrics/ParameterLists
      def update_sync(fingerprint, status: nil, cal_event_id: nil, sync_status: nil, sent: nil, now: Time.now.utc)
        updates = { status: status, cal_event_id: cal_event_id, sync_status: sync_status }.compact
        updates[:needs_review] = false if status == "synced"
        updates[:calendar_copy] = self.class.calendar_copy(sent) if sent && cal_event_id
        update_existing(fingerprint, updates, now: now) do |existing_data, payload|
          next unless sent && rescheduled?(sent, existing_data)

          payload.delete(:needs_review) # the parent hasn't seen the new days or dates
          review_again!(payload, existing_data.merge(payload))
        end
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
          evening_time: data[:evening_time] || ValidationConstants::DEFAULT_EVENING_TIME,
          source: data[:source] || "extracted",
          status: data[:status] || "pending",
          cal_event_id: data[:cal_event_id],
          sync_status: data[:sync_status] || "unsynced",
          newsletter_sha256: data[:newsletter_sha256],
          newsletter_sha256s: NewsletterProvenance.shas(data[:newsletter_sha256], data[:newsletter_sha256s]),
          source_quote: data[:source_quote],
          confidence: data[:confidence],
          needs_review: data[:needs_review],
          edited_fields: Array(data[:edited_fields]),
          expires_at: data[:expires_at],
          created_at: data[:created_at],
          updated_at: data[:updated_at],
          **no_school_fields(data), **pattern_fields(data)
        }
      end

      private

      def pattern_fields(data)
        { repeats: RoutineDays.new(data).repeats, month_week: data[:month_week], fortnight_from: data[:fortnight_from] }
      end

      # Saving "weekly" on a routine that never said so isn't a change.
      def note_edits!(payload, existing_data, fields)
        patterns = [existing_data, existing_data.merge(payload)].map { |data| RoutineDays.new(data).pattern }
        super(payload, existing_data, patterns.uniq.one? ? fields - RoutineDays::PATTERN_FIELDS : fields)
      end

      def no_school_fields(data)
        { runs_without_school: data[:runs_without_school] == true,
          calendar_copy: (symbolize_keys(data[:calendar_copy]) if data[:calendar_copy]) }
      end

      def last_date(data) = data[:end_date]

      # The copy describes an entry that has gone.
      def no_link = super.merge(calendar_copy: nil)

      def reassignable_records
        list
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

      def merge_upsert_payload(existing_data, write_payload, now, existing:, keep_days:)
        if existing
          preserve_existing_fields!(write_payload, existing_data, %i[status sync_status cal_event_id])
          incoming_sha = write_payload[:newsletter_sha256]
          incoming_shas = Array(write_payload[:newsletter_sha256s])
          unless blank_value?(existing_data[:newsletter_sha256])
            write_payload[:newsletter_sha256] = existing_data[:newsletter_sha256]
          end
          write_payload[:newsletter_sha256s] = NewsletterProvenance.shas(
            write_payload[:newsletter_sha256],
            [*Array(existing_data[:newsletter_sha256s]), incoming_sha, *incoming_shas]
          )
          merge_saved_routine!(write_payload, existing_data, now, keep_days: keep_days)
        else
          routine_state_defaults(source: "extracted").each do |field, value|
            write_payload[field] ||= value
          end
          write_payload[:newsletter_sha256s] = NewsletterProvenance.shas(
            write_payload[:newsletter_sha256], write_payload[:newsletter_sha256s]
          )
        end
        apply_routine_ttl!(
          write_payload, write_payload[:end_date], now, calendar_linked: calendar_linked?(write_payload)
        )
        write_payload
      end

      def update_existing(fingerprint, updates, now: Time.now.utc, by_parent: [])
        doc_ref = col(COLLECTION).doc(fingerprint.to_s)
        doc_id, merged = transactional_update(
          doc_ref, updates, now: now, not_found_message: "Routine #{fingerprint} not found"
        ) do |existing_data, payload|
          note_edits!(payload, existing_data, by_parent)
          yield(existing_data, payload) if block_given?
          combined = existing_data.merge(payload)
          apply_routine_ttl!(payload, combined[:end_date], now, calendar_linked: calendar_linked?(combined))
        end
        normalize(doc_id, merged)
      end
    end
  end
end
