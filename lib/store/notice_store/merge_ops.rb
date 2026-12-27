# frozen_string_literal: true

module SchoolBell
  module Store
    module NoticeStoreMergeOps
      ALREADY_MERGED_ERROR = "One of these events was already merged into another one. " \
                             "Refresh the page and try again."
      MERGE_CALENDAR_ERROR = "Cannot merge an event linked to Google Calendar; " \
                             "keep it as the target or remove it from Google Calendar first"
      NO_DUPLICATE = { possible_duplicate_of: nil, possible_duplicate_title: nil }.freeze

      # `compared` holds the details that showed two events to be the same. If
      # either event has changed since, or the target has been merged into another
      # one, they aren't merged.
      def merge_into(source_fingerprint, target_fingerprint, compared: [])
        source_id = source_fingerprint.to_s
        target_id = target_fingerprint.to_s
        raise ArgumentError, "Cannot merge notice into itself" if source_id == target_id

        merge_batch([source_id], target_id, compared: compared)
      end

      # All-or-nothing batch merge (#72): every source and the target root
      # are read inside one transaction (reads before writes), sources are
      # folded cumulatively into the target updates, mutable field
      # overrides are folded into the same write, and the target is set
      # once plus each source once. A source already merged into the same
      # target is skipped; one merged elsewhere, or with no target recorded,
      # aborts the whole batch (#16).
      # rubocop:disable-next Metrics/AbcSize
      def merge_batch(source_fingerprints, target_fingerprint, field_overrides: {}, compared: [])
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

          assert_unchanged!(compared, source_data_by_id.merge(resolved_target_id => target_data))
          applicable_ids = merge_batch_applicable_sources(tx, source_ids, source_data_by_id, resolved_target_id)
          combined, target_updates = fold_merge_sources(applicable_ids, source_data_by_id, target_data, now)
          clear_settled_duplicate!(tx, target_updates, target_data, [resolved_target_id, *source_ids])
          combined = apply_merge_batch_overrides!(target_updates, combined, overrides) unless overrides.empty?
          bring_back_skipped!(target_updates, target_data, source_data_by_id.values_at(*applicable_ids))
          recalculate_notice_ttl!(target_updates, combined, now) if applicable_ids.any? || overrides.any?

          tx.set(target_ref, target_updates, merge: true) unless target_updates.empty?
          applicable_ids.each do |id|
            source_updates = merged_source_updates(resolved_target_id, source_data_by_id[id], combined, now, compared)
            tx.set(col(NoticeStore::COLLECTION).doc(id), source_updates, merge: true)
          end
          combined.merge(target_updates)
        end

        normalize(resolved_target_id, merged)
      end

      private

      def read_merge_sources(transaction, source_ids)
        source_ids.to_h do |source_id|
          snap = transaction.get(col(NoticeStore::COLLECTION).doc(source_id))
          raise NotFoundError, "Source notice #{source_id} not found" unless snap.exists?

          [source_id, symbolize_keys(snap.data)]
        end
      end

      def merge_batch_applicable_sources(transaction, source_ids, source_data_by_id, resolved_target_id)
        source_ids.reject do |source_id|
          data = source_data_by_id[source_id]
          if data[:status] == "merged"
            existing_root = existing_merge_root(transaction, data)
            raise ArgumentError, ALREADY_MERGED_ERROR if existing_root != resolved_target_id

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
        sources = source_data_by_id.values_at(*source_ids)
        assert_reminder_kept_open!(sources, target_data)
        sources.each do |source|
          updates = Notice::MergePolicy.build_merge_target_updates(source, combined, now)
          target_updates.merge!(updates)
          combined = combined.merge(updates)
        end
        edits = merged_edits(sources, combined)
        edits.merge!(merged_tick(sources, combined), merged_no_school(sources, combined))
        edits.merge!(merged_idea(sources, target_data, combined))
        edits.merge!(released_note(combined.merge(edits))) if edits[:prep_idea_used]
        [combined.merge(edits), target_updates.merge(edits)]
      end

      # An added event is marked if this changes what the calendar should say.
      def merged_idea(sources, target_data, combined)
        idea = sources.reduce({}) { |kept, source| kept.merge(PrepDetails.combined_idea(combined.merge(kept), source)) }
        changed = PrepDetails.line(combined.merge(idea)) != PrepDetails.line(target_data)
        idea[:details_updated] = true if changed && Notice::MergePolicy.in_calendar?(target_data)
        idea
      end

      # As "Use this" does, a used suggestion lets go of a note that a parent
      # cleared, so that a later newsletter's note can still replace it.
      def released_note(kept)
        return {} if PrepDetails.notes(kept) || !Array(kept[:edited_fields]).include?("prep_notes")

        { edited_fields: kept[:edited_fields] - ["prep_notes"] }
      end

      # One tick covers the family, so a to-do done on any of them is done.
      def merged_tick(sources, kept)
        done_at = sources.filter_map { |source| source[:to_do_done_at] }.first
        done_at && blank_value?(kept[:to_do_done_at]) ? { to_do_done_at: done_at } : {}
      end

      # A yes from an event that a parent skipped had stopped counting.
      def merged_no_school(sources, kept)
        return {} unless kept[:no_school].nil?

        answers = sources.map { |source| source[:status] == "skipped" && source[:no_school] ? nil : source[:no_school] }
        answers.compact.empty? ? {} : { no_school: answers.include?(true) }
      end

      def assert_reminder_kept_open!(sources, target_data)
        return unless FieldLookup.reminder?(target_data) && merged_tick(sources, target_data).any?

        raise ReminderError, "This merge would tick off a to-do that still has a reminder in Google Calendar. " \
                             "Remove the reminder first."
      end

      # A detail that a parent typed on a merged event is still their edit on the
      # kept one. So is one they cleared, if the kept event has none either.
      def merged_edits(sources, kept)
        typed = sources.flat_map do |source|
          EditedFields.locked(source).select { |field| comparable(source[field]) == comparable(kept[field]) }
        end
        typed.empty? ? {} : { edited_fields: Array(kept[:edited_fields]) | typed.map(&:to_s) }
      end

      def apply_merge_batch_overrides!(target_updates, combined, overrides)
        payload = overrides.dup
        target = combined
        payload[:prep_idea_used] = false if payload.key?(:prep_notes)
        combined = apply_edit_guards!(payload, target)
        note_edits!(payload, target, NoticeStore::MUTABLE_NOTICE_FIELDS)
        picked = overrides.keys.any? { |field| comparable(payload[field]) != comparable(target[field]) }
        payload[:details_updated] = true if picked && Notice::MergePolicy.in_calendar?(target)
        target_updates.merge!(payload)
        combined
      end

      # Otherwise merging into an event skipped earlier would hide both.
      def bring_back_skipped!(target_updates, target_data, sources)
        return unless target_data[:status] == "skipped" && sources.any? { |data| data[:status] != "skipped" }

        target_updates[:status] = calendar_linked?(target_data) ? "approved" : "pending"
      end

      # Only a clean-up compares the events. Nobody chose between their details then,
      # so a later scan can still correct them.
      def merged_source_updates(resolved_target_id, source_data, kept, now, compared)
        {
          status: "merged",
          merged_into: resolved_target_id,
          overruled: compared.empty? ? Notice::OverruledDetails.between(source_data, kept) : [],
          updated_at: now,
          **NO_DUPLICATE
        }
      end

      def merged_next_id(data)
        next_id = data[:merged_into].to_s
        next_id if data[:status] == "merged" && !next_id.empty?
      end

      # The details chosen against an event in every merge between it and the kept
      # one. Nil if one of those merges is older than the record of them.
      def overruled_on_the_way(transaction, merged_id, kept_id)
        overruled = []
        until merged_id == kept_id
          data = symbolize_keys(transaction.get(col(NoticeStore::COLLECTION).doc(merged_id)).data)
          return nil unless data[:overruled]

          overruled |= data[:overruled]
          merged_id = merged_next_id(data)
        end
        overruled
      end

      # The event named in a "Possible duplicate" badge may be one that is being
      # merged now, or have been merged into one of them earlier.
      def clear_settled_duplicate!(transaction, target_updates, target_data, merged_ids)
        named = target_data[:possible_duplicate_of]
        return if blank_value?(named)

        root_id = existing_merge_root(transaction, { merged_into: named })
        target_updates.merge!(NO_DUPLICATE) if merged_ids.include?(root_id)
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
          snap = transaction.get(col(NoticeStore::COLLECTION).doc(root_id))
          return nil unless snap.exists?

          data = symbolize_keys(snap.data)
          next_id = merged_next_id(data)
          return root_id unless next_id

          root_id = next_id
        end
      end

      def assert_unchanged!(compared, current_by_id)
        changed = compared.any? do |copy|
          current = current_by_id[copy[:fingerprint]]
          current.nil? || normalize(copy[:fingerprint], current).slice(*copy.keys) != copy
        end
        raise ArgumentError, "An event changed while duplicates were being checked" if changed
      end

      def assert_mergeable_source!(data)
        if FieldLookup.reminder?(data)
          raise ReminderError, "Cannot merge away an event with a reminder in Google Calendar; " \
                               "keep it as the target or remove the reminder first"
        end
        return unless data[:status] == "approved" || calendar_linked?(data)

        raise ArgumentError, MERGE_CALENDAR_ERROR
      end

      def walk_merge_target(target_id, visited:, not_found_message:)
        current_id = target_id
        loop do
          raise ArgumentError, ALREADY_MERGED_ERROR if visited[current_id]

          visited[current_id] = true
          ref = col(NoticeStore::COLLECTION).doc(current_id)
          snap = yield(current_id, ref)
          raise NotFoundError, not_found_message.call(current_id) unless snap.exists?

          data = symbolize_keys(snap.data)
          next_id = merged_next_id(data)
          return [current_id, ref, data] unless next_id

          current_id = next_id
        end
      end
    end
  end
end
