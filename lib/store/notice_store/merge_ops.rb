# frozen_string_literal: true

module SchoolBell
  module Store
    module NoticeStoreMergeOps # rubocop:disable Metrics/ModuleLength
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

      private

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
        NoticeStore::ENRICHABLE_FIELDS.each do |field|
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
    end
  end
end
