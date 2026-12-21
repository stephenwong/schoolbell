# frozen_string_literal: true

module SchoolBell
  module Store
    module NoticeStoreMergeOps
      MERGE_CALENDAR_ERROR = "Cannot merge an event linked to Google Calendar; " \
                             "keep it as the target or remove it from Google Calendar first"

      def merge_into(source_fingerprint, target_fingerprint)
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
          assert_mergeable_source!(source_data)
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

      def preflight_merge_batch!(source_ids, target_id)
        source_ids.each do |source_id|
          snap = col("notices").doc(source_id).get
          raise NotFoundError, "Source notice #{source_id} not found" unless snap.exists?

          assert_mergeable_source!(symbolize_keys(snap.data))
        end

        walk_merge_target(
          target_id,
          visited: source_ids.to_h { |id| [id, true] },
          not_found_message: ->(_id) { "Target notice #{target_id} not found" }
        ) { |_id, ref| ref.get }
      end

      def assert_mergeable_source!(data)
        return unless data[:status] == "approved" || !data[:cal_event_id].to_s.strip.empty?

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
