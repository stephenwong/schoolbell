# frozen_string_literal: true

require "date"
require_relative "collection_helpers"

module SchoolBell
  module Store
    class NoticeStore # rubocop:disable Metrics/ClassLength
      include CollectionHelpers

      TTL_DAYS = 180
      MIN_TTL_DAYS = 30
      SECONDS_PER_DAY = CollectionHelpers::SECONDS_PER_DAY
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

      def update_sync(fingerprint, status: nil, cal_event_id: nil, sync_status: nil, details_updated: :omit)
        updates = { status: status, cal_event_id: cal_event_id, sync_status: sync_status }.compact
        if details_updated == :omit
          updates[:details_updated] = false if status == "approved"
        else
          updates[:details_updated] = details_updated
        end
        update_existing(fingerprint, updates)
      end

      def bulk_update_sync(fingerprints, status:, details_updated: :omit, now: Time.now.utc)
        ids = Array(fingerprints).map(&:to_s).uniq.reject(&:empty?)
        return [] if ids.empty?

        updates = { status: status, updated_at: now }
        if details_updated == :omit
          updates[:details_updated] = false if status == "approved"
        else
          updates[:details_updated] = details_updated
        end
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

      def merge_into(source_fingerprint, target_fingerprint) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
        source_id = source_fingerprint.to_s
        target_id = target_fingerprint.to_s
        raise ArgumentError, "Cannot merge notice into itself" if source_id == target_id

        source_ref = col("notices").doc(source_id)
        now = Time.now.utc
        resolved_target_id = target_id

        merged = @client.transaction do |tx|
          source_snap = tx.get(source_ref)
          raise NotFoundError, "Source notice #{source_id} not found" unless source_snap.exists?

          source_data = symbolize_keys(source_snap.data)
          if source_data[:status] == "approved" || !source_data[:cal_event_id].to_s.strip.empty?
            raise ArgumentError, "Cannot merge an event linked to Google Calendar; " \
                                 "keep it as the target or remove it from Google Calendar first"
          end
          resolved_target_id, target_ref, target_data = resolve_merge_target(tx, target_id, source_id)
          target_updates = build_merge_target_updates(source_data, target_data, now)
          if target_data[:possible_duplicate_of].to_s == source_id
            target_updates[:possible_duplicate_of] = nil
            target_updates[:possible_duplicate_title] = nil
          end
          source_updates = {
            status: "merged",
            merged_into: resolved_target_id,
            possible_duplicate_of: nil,
            possible_duplicate_title: nil,
            updated_at: now
          }

          tx.set(target_ref, target_updates, merge: true)
          tx.set(source_ref, source_updates, merge: true)
          target_data.merge(target_updates)
        end

        normalize(resolved_target_id, merged)
      end

      def merge_batch(source_fingerprints, target_fingerprint, field_overrides: {})
        target_id = target_fingerprint.to_s
        source_ids = Array(source_fingerprints).map(&:to_s).uniq.reject { |id| id.empty? || id == target_id }
        preflight_merge_batch!(source_ids, target_id)

        source_ids.each do |source_id|
          result = merge_into(source_id, target_id)
          target_id = result[:fingerprint]
        end

        overrides = filter_mutable_fields(field_overrides || {})
        return update_fields(target_id, overrides) unless overrides.empty?

        get(target_id)
      end

      def preflight_merge_batch!(source_ids, target_id) # rubocop:disable Metrics/AbcSize
        source_ids.each do |source_id|
          snap = col("notices").doc(source_id).get
          raise NotFoundError, "Source notice #{source_id} not found" unless snap.exists?

          data = symbolize_keys(snap.data)
          next unless data[:status] == "approved" || !data[:cal_event_id].to_s.strip.empty?

          raise ArgumentError, "Cannot merge an event linked to Google Calendar; " \
                               "keep it as the target or remove it from Google Calendar first"
        end

        visited = source_ids.to_h { |id| [id, true] }
        current_id = target_id
        loop do
          raise ArgumentError, "Cannot merge notice into a cycle" if visited[current_id]

          visited[current_id] = true
          snap = col("notices").doc(current_id).get
          raise NotFoundError, "Target notice #{target_id} not found" unless snap.exists?

          data = symbolize_keys(snap.data)
          next_id = data[:merged_into].to_s
          break unless data[:status] == "merged" && !next_id.empty?

          current_id = next_id
        end
      end
      private :preflight_merge_batch!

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
        data = symbolize_keys(raw)
        {
          fingerprint: id, title: data[:title], start_date: data[:start_date], end_date: data[:end_date],
          start_time: data[:start_time], end_time: data[:end_time],
          all_day: data.fetch(:all_day, false) == true, year_groups: Array(data[:year_groups]),
          location: data[:location], action_required: normalize_action_required(data.fetch(:action_required, false)),
          deadline: data[:deadline], status: data[:status] || "pending", cal_event_id: data[:cal_event_id],
          newsletter_sha256: data[:newsletter_sha256], sync_status: data[:sync_status] || "unsynced",
          confidence: data[:confidence], source_quote: data[:source_quote], section_name: data[:section_name],
          mentions: normalize_mentions(data[:mentions]),
          needs_review: data[:needs_review], details_updated: data[:details_updated] == true
        }.merge(normalize_metadata(data))
      end

      private

      def merge_upsert_payload(existing_data, payload, now, existing:)
        write_payload = payload.merge(created_at: existing_data.fetch(:created_at, now))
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
        %i[status sync_status cal_event_id].each do |field|
          write_payload[field] = existing_data[field] if existing_data.key?(field)
        end
        if blank_value?(write_payload[:category]) && !blank_value?(existing_data[:category])
          write_payload[:category] = existing_data[:category]
        end

        changed = preserve_canonical_fields!(write_payload, existing_data)
        changed = true if preserve_blank_enrichable_fields!(write_payload, existing_data)
        changed = true if apply_merge_context!(write_payload, existing_data, write_payload)
        return unless (existing_data[:status] == "approved" && changed) || existing_data[:details_updated] == true

        write_payload[:details_updated] = true
      end

      def preserve_canonical_fields!(write_payload, existing_data)
        changed = false
        %i[title start_date end_date].each do |field|
          if !blank_value?(existing_data[field])
            write_payload[field] = existing_data[field]
          elsif !blank_value?(write_payload[field])
            changed = true
          end
        end
        existing_years = Array(existing_data[:year_groups])
        incoming_years = Array(write_payload[:year_groups])
        merged_years = (existing_years + incoming_years).uniq
        write_payload[:year_groups] = merged_years
        changed = true if merged_years != existing_years
        changed
      end

      def preserve_blank_enrichable_fields!(write_payload, existing_data)
        changed = false
        ENRICHABLE_FIELDS.each do |field|
          incoming = write_payload[field]
          if field == :action_required
            preserve_action_required!(write_payload, existing_data, incoming)
            changed = true if action_required_changed?(existing_data, incoming)
          elsif blank_value?(incoming)
            write_payload[field] = existing_data[field] if existing_data.key?(field)
          elsif incoming != existing_data[field]
            changed = true
          end
        end
        changed
      end

      def preserve_action_required!(write_payload, existing_data, incoming)
        existing = existing_data[:action_required]
        if action_required_present?(incoming)
          if incoming == true && existing.is_a?(String) && !existing.strip.empty?
            write_payload[:action_required] = existing
          end
          return
        end

        return unless existing_data.key?(:action_required) && action_required_present?(existing)

        write_payload[:action_required] = existing
      end

      def action_required_changed?(existing_data, incoming)
        return false unless action_required_present?(incoming)

        existing = existing_data[:action_required]
        return false if incoming == true && existing.is_a?(String) && !existing.strip.empty?
        return true if existing == true && incoming.is_a?(String)

        incoming != existing
      end

      def resolve_merge_target(transaction, target_id, source_id)
        visited = { source_id => true }
        current_id = target_id
        loop do
          raise ArgumentError, "Cannot merge notice into a cycle" if visited[current_id]

          visited[current_id] = true
          ref = col("notices").doc(current_id)
          snap = transaction.get(ref)
          raise NotFoundError, "Target notice #{current_id} not found" unless snap.exists?

          data = symbolize_keys(snap.data)
          next_id = data[:merged_into].to_s
          return [current_id, ref, data] unless data[:status] == "merged" && !next_id.empty?

          current_id = next_id
        end
      end

      def build_merge_target_updates(source_data, target_data, now)
        updates = { updated_at: now }
        changed = enrich_target_fields!(updates, source_data, target_data)
        changed = true if apply_merge_context!(updates, target_data, source_data)
        updates[:year_groups] = (Array(target_data[:year_groups]) + Array(source_data[:year_groups])).uniq
        updates[:details_updated] = true if target_data[:status] == "approved" && changed
        updates
      end

      def enrich_target_fields!(updates, source_data, target_data)
        changed = false
        ENRICHABLE_FIELDS.each do |field|
          source_val = source_data[field]
          if field == :action_required
            next unless !action_required_present?(target_data[field]) && action_required_present?(source_val)
          elsif !blank_value?(target_data[field]) || blank_value?(source_val)
            next
          end

          updates[field] = source_val
          changed = true
        end
        changed
      end

      def apply_merge_context!(updates, primary_data, secondary_data)
        all_day_cleared = false
        if primary_data[:all_day] == true && !blank_value?(secondary_data[:start_time])
          updates[:all_day] = false
          all_day_cleared = true
        end
        best_quote = preferred_source_quote(primary_data[:source_quote], secondary_data[:source_quote])
        updates[:source_quote] = best_quote if best_quote && !best_quote.to_s.strip.empty?
        mentions = collect_mentions(primary_data, secondary_data)
        updates[:mentions] = mentions unless mentions.empty?
        all_day_cleared
      end

      def normalize_metadata(data)
        {
          possible_duplicate_of: data[:possible_duplicate_of],
          possible_duplicate_title: data[:possible_duplicate_title],
          merged_into: data[:merged_into],
          category: data[:category],
          likely_routine: data[:likely_routine] == true,
          expires_at: data[:expires_at],
          created_at: data[:created_at],
          updated_at: data[:updated_at]
        }
      end

      def normalize_mentions(raw_mentions)
        seen = {}
        result = []
        Array(raw_mentions).each do |entry|
          break if result.size >= MAX_MENTIONS
          next unless entry.is_a?(Hash)

          item = symbolize_keys(entry)
          quote = item[:quote].to_s.strip
          next if quote.empty?

          key = quote.downcase.gsub(/\s+/, " ")
          next if seen[key]

          seen[key] = true
          result << {
            quote: quote,
            section_name: item[:section_name],
            newsletter_sha256: item[:newsletter_sha256]
          }
        end
        result
      end

      def collect_mentions(*sources)
        combined = []
        sources.each do |source|
          combined.concat(Array(source[:mentions]))
          quote = source[:source_quote].to_s.strip
          next if quote.empty?

          combined << {
            quote: quote,
            section_name: source[:section_name],
            newsletter_sha256: source[:newsletter_sha256]
          }
        end
        normalize_mentions(combined)
      end

      def preferred_source_quote(primary_quote, secondary_quote)
        primary = primary_quote.to_s.strip
        secondary = secondary_quote.to_s.strip
        return primary_quote if secondary.empty?
        return secondary_quote if primary.empty?

        secondary.length > primary.length ? secondary_quote : primary_quote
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
        return true if value == true
        return false if value.nil? || value == false
        return false unless value.is_a?(String)

        stripped = value.strip
        stripped.empty? ? false : stripped
      end

      def action_required_present?(value)
        value == true || (value.is_a?(String) && !value.strip.empty?)
      end

      def calendar_linked?(data)
        data[:cal_event_id].to_s.strip != "" && data[:sync_status].to_s != "detached"
      end

      def filter_mutable_fields(params)
        symbolize_keys(params).slice(*MUTABLE_NOTICE_FIELDS)
      end

      def extract_notice_payload(fingerprint, data)
        { fingerprint: fingerprint }.merge(data.slice(*UPSERTABLE_NOTICE_FIELDS))
      end
    end # rubocop:enable Metrics/ClassLength
  end
end
