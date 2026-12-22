# frozen_string_literal: true

module SchoolBell
  module Store
    module NoticeStoreMergeOps # rubocop:disable Metrics/ModuleLength
      MERGE_CALENDAR_ERROR = "Cannot merge an event linked to Google Calendar; " \
                             "keep it as the target or remove it from Google Calendar first"

      def merge_into(source_fingerprint, target_fingerprint) # rubocop:disable Metrics/AbcSize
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
          if source_data[:status] == "merged"
            # Already merged elsewhere (#16): same root as requested is an
            # idempotent no-op success; any other (or blank) root refuses.
            resolved_target_id, target_data =
              resolve_already_merged_target(tx, source_id, source_data, target_id)
            target_data
          else
            assert_mergeable_source!(source_data)
            resolved_target_id, target_ref, target_data = resolve_merge_target(tx, target_id, source_id)
            target_updates = build_merge_target_updates(source_data, target_data, now)
            if target_data[:possible_duplicate_of].to_s == source_id
              target_updates[:possible_duplicate_of] = nil
              target_updates[:possible_duplicate_title] = nil
            end
            source_updates = merged_source_updates(resolved_target_id, now)

            tx.set(target_ref, target_updates, merge: true)
            tx.set(source_ref, source_updates, merge: true)
            target_data.merge(target_updates)
          end
        end

        normalize(resolved_target_id, merged)
      end

      # All-or-nothing batch merge (#72): every source and the target root
      # are read inside one transaction (reads before writes), sources are
      # folded cumulatively into the target updates, mutable field
      # overrides are folded into the same write, and the target is set
      # once plus each source once. Already-merged sources follow the same
      # target-aware rule as merge_into (#16): same root is a no-op for
      # that source, a different/blank root aborts the whole batch.
      def merge_batch(source_fingerprints, target_fingerprint, field_overrides: {}) # rubocop:disable Metrics/AbcSize
        target_id = target_fingerprint.to_s
        source_ids = Array(source_fingerprints).map(&:to_s).uniq.reject { |id| id.empty? || id == target_id }
        if source_ids.size > NoticeStore::MAX_MERGE_BATCH_SOURCES
          raise ArgumentError, "Too many events selected (max #{NoticeStore::MAX_MERGE_BATCH_SOURCES})"
        end

        overrides = filter_mutable_fields(field_overrides || {})
        now = Time.now.utc
        resolved_target_id = target_id

        merged = @client.transaction do |tx|
          source_data_by_id = read_merge_sources(tx, source_ids)
          resolved_target_id, target_ref, target_data = walk_merge_target(
            target_id,
            visited: source_ids.to_h { |id| [id, true] },
            not_found_message: ->(_id) { "Target notice #{target_id} not found" }
          ) { |_id, ref| tx.get(ref) }

          applicable_ids = merge_batch_applicable_sources(tx, source_ids, source_data_by_id, resolved_target_id)
          combined, target_updates = fold_merge_sources(applicable_ids, source_data_by_id, target_data, now)
          combined = apply_merge_batch_overrides!(target_updates, combined, overrides, now) unless overrides.empty?

          tx.set(target_ref, target_updates, merge: true) unless target_updates.empty?
          applicable_ids.each do |source_id|
            tx.set(col("notices").doc(source_id), merged_source_updates(resolved_target_id, now), merge: true)
          end
          combined
        end

        normalize(resolved_target_id, merged)
      end

      private

      def read_merge_sources(transaction, source_ids)
        source_ids.to_h do |source_id|
          snap = transaction.get(col("notices").doc(source_id))
          raise NotFoundError, "Source notice #{source_id} not found" unless snap.exists?

          [source_id, symbolize_keys(snap.data)]
        end
      end

      def merge_batch_applicable_sources(transaction, source_ids, source_data_by_id, resolved_target_id)
        source_ids.reject do |source_id|
          data = source_data_by_id[source_id]
          if data[:status] == "merged"
            existing_root = existing_merge_root(transaction, data)
            if existing_root.nil? || existing_root != resolved_target_id
              raise ArgumentError, already_merged_message(source_id, existing_root, resolved_target_id)
            end

            true
          else
            assert_mergeable_source!(data)
            false
          end
        end
      end

      def fold_merge_sources(source_ids, source_data_by_id, target_data, now)
        combined = target_data
        target_updates = {}
        source_ids.each do |source_id|
          updates = build_merge_target_updates(source_data_by_id[source_id], combined, now)
          if combined[:possible_duplicate_of].to_s == source_id
            updates[:possible_duplicate_of] = nil
            updates[:possible_duplicate_title] = nil
          end
          target_updates.merge!(updates)
          combined = combined.merge(updates)
        end
        [combined, target_updates]
      end

      def apply_merge_batch_overrides!(target_updates, combined, overrides, now)
        payload = overrides.dup
        recalculate_ttl = payload.key?(:start_date) || payload.key?(:end_date)
        guard_action_required_text!(payload, combined)
        combined = combined.merge(payload)
        clamp_inverted_date_range!(payload, combined)
        target_updates.merge!(payload)
        if recalculate_ttl
          target_updates[:expires_at] = compute_expires_at(
            combined[:end_date] || combined[:start_date], now,
            calendar_linked: calendar_linked?(combined)
          )
        end
        combined
      end

      def merged_source_updates(resolved_target_id, now)
        {
          status: "merged",
          merged_into: resolved_target_id,
          possible_duplicate_of: nil,
          possible_duplicate_title: nil,
          updated_at: now
        }
      end

      # Root id a merged source already points at (following its
      # merged_into chain), or nil when the chain is blank, cycles, or
      # leaves the collection.
      def existing_merge_root(transaction, source_data)
        root_id = source_data[:merged_into].to_s
        return nil if root_id.empty?

        visited = {}
        loop do
          return nil if visited[root_id]

          visited[root_id] = true
          snap = transaction.get(col("notices").doc(root_id))
          return nil unless snap.exists?

          data = symbolize_keys(snap.data)
          next_id = data[:merged_into].to_s
          return root_id unless data[:status] == "merged" && !next_id.empty?

          root_id = next_id
        end
      end

      # For an already-merged source (#16): returns [requested root id,
      # root data] when the source's existing root equals the requested
      # root (no-op success), otherwise raises ArgumentError.
      def resolve_already_merged_target(transaction, source_id, source_data, target_id)
        resolved_target_id, _target_ref, target_data = resolve_merge_target(transaction, target_id, source_id)
        existing_root = existing_merge_root(transaction, source_data)
        if existing_root.nil? || existing_root != resolved_target_id
          raise ArgumentError, already_merged_message(source_id, existing_root, resolved_target_id)
        end

        [resolved_target_id, target_data]
      end

      def already_merged_message(source_id, existing_root, requested_root)
        "Source notice #{source_id} already merged into #{existing_root || "another event"}; " \
          "cannot merge into #{requested_root}"
      end

      def assert_mergeable_source!(data)
        return unless data[:status] == "approved" || calendar_linked?(data)

        raise ArgumentError, MERGE_CALENDAR_ERROR
      end

      def resolve_merge_target(transaction, target_id, source_id)
        walk_merge_target(
          target_id,
          visited: { source_id => true },
          not_found_message: ->(id) { "Target notice #{id} not found" }
        ) { |_id, ref| transaction.get(ref) }
      end

      def walk_merge_target(target_id, visited:, not_found_message:)
        current_id = target_id
        loop do
          raise ArgumentError, "Cannot merge notice into a cycle" if visited[current_id]

          visited[current_id] = true
          ref = col("notices").doc(current_id)
          snap = yield(current_id, ref)
          raise NotFoundError, not_found_message.call(current_id) unless snap.exists?

          data = symbolize_keys(snap.data)
          next_id = data[:merged_into].to_s
          return [current_id, ref, data] unless data[:status] == "merged" && !next_id.empty?

          current_id = next_id
        end
      end

      def build_merge_target_updates(source_data, target_data, now)
        Notice::MergePolicy.build_merge_target_updates(source_data, target_data, now)
      end

      def enrich_target_fields!(updates, source_data, target_data)
        Notice::MergePolicy.enrich_target_fields!(updates, source_data, target_data)
      end

      def apply_merge_context!(updates, primary_data, secondary_data)
        Notice::MergePolicy.apply_merge_context!(updates, primary_data, secondary_data)
      end

      def collect_mentions(*sources)
        Notice::MergePolicy.collect_mentions(*sources)
      end

      def preferred_source_quote(primary_quote, secondary_quote)
        Notice::MergePolicy.preferred_source_quote(primary_quote, secondary_quote)
      end
    end
  end
end
