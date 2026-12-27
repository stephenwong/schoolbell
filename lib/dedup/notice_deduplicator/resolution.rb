# frozen_string_literal: true

require_relative "../dedup_policy"
require_relative "../deduper"
require_relative "../../field_lookup"
require_relative "../../store/edited_fields"

module SchoolBell
  module Dedup
    class NoticeDeduplicator
      module Resolution
        AUTO_MERGE_THRESHOLD = DedupPolicy::AUTO_MERGE_THRESHOLD
        POSSIBLE_DUP_THRESHOLD = DedupPolicy::POSSIBLE_DUP_THRESHOLD
        COMPARED_FIELDS = %i[
          fingerprint title start_date end_date start_time location year_groups status no_school
        ].freeze

        private

        def resolve_batch!(batch, counts, deadline: nil)
          if @enabled && @decisions_client
            return false if deadline_exceeded?(deadline)

            answers = decide_with_deadline(batch, deadline)
            validate_decisions_answers!(batch[:entries], answers)
            apply_decisions_entries(batch[:entries], counts, answers, deadline: deadline)
            true
          else
            apply_fallback_entries(batch[:entries], counts, deadline: deadline)
            false
          end
        rescue Extraction::DecisionError, QuotaErrors::QuotaError => e
          log_fallback(e, batch[:entries].size)
          # Fallback writes must never start once the deadline has passed (#13).
          apply_fallback_entries(batch[:entries], counts, deadline: deadline) unless deadline_exceeded?(deadline)
          false
        end

        # Pass the sweep deadline through only when one is set, so existing
        # no-deadline callers (and their Decisions doubles) are unaffected.
        def decide_with_deadline(batch, deadline)
          if deadline
            @decisions_client.decide(input: batch[:input], questions: batch[:questions], deadline: deadline)
          else
            @decisions_client.decide(input: batch[:input], questions: batch[:questions])
          end
        end

        # Pre-validate every asked _dup answer before any mutation (#11
        # deduper analogue): a missing/unusable answer raises DecisionError
        # so the rescue above falls back to the pure-Ruby matcher for the
        # whole batch instead of silently treating entries as distinct.
        def validate_decisions_answers!(entries, answers)
          entries.each do |entry|
            allowed_ids = entry[:shortlist].map { |cand| cand[:id] }
            dup_key = DedupPolicy.answer_key(entry[:id], "dup")
            answer = answers.is_a?(Hash) ? answers[dup_key] : nil
            next if @enricher.usable_duplicate_answer?(answer, allowed_ids)

            raise Extraction::DecisionError, "Decisions API missing usable #{dup_key}"
          end
        end

        def apply_decisions_entries(entries, counts, answers, deadline: nil)
          thresholds = { auto: AUTO_MERGE_THRESHOLD, flag: POSSIBLE_DUP_THRESHOLD }
          apply_entries(entries, counts, thresholds: thresholds, deadline: deadline) do |entry|
            dup_answer = answers[DedupPolicy.answer_key(entry[:id], "dup")]
            picked_id, prob = @enricher.extract_duplicate_choice(dup_answer)
            # Individual argmax probability alone drives merge/skip/flag
            # in the deduper (#12); the aggregate existence probability is
            # matcher-only flagging and must not be consulted here.
            [find_candidate(entry[:shortlist], picked_id), prob]
          end
        end

        def apply_fallback_entries(entries, counts, deadline: nil)
          thresholds = { auto: DuplicateMatcherFallback::HIGH_OVERLAP,
                         flag: DuplicateMatcherFallback::MED_OVERLAP }
          apply_entries(entries, counts, thresholds: thresholds, deadline: deadline) do |entry|
            best_fallback_match(entry[:notice], entry[:shortlist])
          end
        end

        def apply_entries(entries, counts, thresholds:, deadline: nil)
          events = entries.flat_map { |entry| entry[:shortlist] }.select { |cand| cand[:kind] == :event }
          state = { merged_into: {}, skipped: Set.new, counts: counts,
                    events: events.to_h { |cand| [cand[:item][:fingerprint], cand[:item]] } }
          entries.each do |entry|
            break if deadline_exceeded?(deadline)

            source = entry[:notice]
            next if state[:skipped].include?(source[:fingerprint])

            cand, score = yield(entry)
            apply_match(source, cand, score, state, thresholds: thresholds) if cand
          end
        end

        def apply_match(source, cand, score, state, thresholds:)
          auto_threshold = thresholds[:auto]
          flag_threshold = thresholds[:flag]
          if cand[:kind] == :routine
            reminder = score >= auto_threshold && !@fallback.routine_news?(source, cand[:item])
            return (skip_routine_overlap(source, state) if reminder)
          end

          target_fp = resolve_target_fp(cand[:item][:fingerprint], state[:merged_into])
          return if target_fp == source[:fingerprint] || state[:skipped].include?(target_fp)

          kept = state[:events].fetch(target_fp)
          if score >= auto_threshold && !loses_details?(source, kept)
            merge_duplicate(source, kept, state)
          elsif score >= flag_threshold
            flag_possible_duplicate(source, kept, state)
          end
        end

        # Merging two saved events keeps only one date, time and place. A person
        # decides when the date or time differs, or the place for other years.
        def loses_details?(source, kept)
          @fallback.different_event?(source, kept) || Deduper.time_conflict?(source, kept) ||
            left_for_parent?(source, kept)
        end

        # An earlier check may have had a reason not to merge the two, such as a girls'
        # event when the boys' one had joined the general one. The reason isn't saved,
        # but the "Possible duplicate" badge is. So the parent decides if a merge would
        # lose a place, or if the names are so alike that only such a reason kept them apart.
        def left_for_parent?(source, kept)
          flagged_elsewhere?(source, kept) ||
            (flagged_pair?(source, kept) && @fallback.deterministic_event_match(source, [kept]))
        end

        # Two events with the very same name are only kept apart by their places.
        def flagged_elsewhere?(source, kept)
          flagged_pair?(source, kept) && @fallback.places_differ?(source, kept)
        end

        def flagged_pair?(source, kept)
          [[source, kept], [kept, source]].any? { |one, other| one[:possible_duplicate_of] == other[:fingerprint] }
        end

        # Pending + calendar-unlinked per the shared store predicate
        # (CollectionHelpers#calendar_linked?): a detached notice keeps a
        # stale cal_event_id but is no longer linked, so it is mergeable
        # again (#88 deduper prong).
        def pending_source?(notice)
          notice[:status] == "pending" && !calendar_linked?(notice)
        end

        # An event with a reminder is compared like any other, but never merged away.
        def mergeable_source?(notice)
          pending_source?(notice) && !FieldLookup.reminder?(notice)
        end

        def calendar_linked?(notice)
          FieldLookup.calendar_linked?(notice)
        end

        # Per-item writes (#14): a failed write is logged with the source
        # fingerprint and error class and skipped — counts and per-batch
        # state only advance on success, and the sweep continues. This
        # also absorbs the store's already-merged-different-target
        # ArgumentError (#16 caller side).
        # Single per-item write contract (#59): a failed write is logged
        # with the source fingerprint and error class and reports false;
        # callers layer their own state/count mutations inside the block
        # only after the repo write succeeds. Return values of the flag /
        # skip wrappers are not consumed upstream (apply_decision ignores
        # them), so false uniformly replaces their old nil sentinels.
        def attempt_item_write(fingerprint, state)
          yield
        rescue StandardError => e
          state[:counts][:incomplete] += 1
          log_item_failure(fingerprint, e)
          false
        end

        def merge_duplicate(source, kept, state)
          return unless pending_source?(source)
          return flag_possible_duplicate(source, kept, state) if parent_decides?(source, kept)

          compared = [source, kept].map { |notice| notice.slice(*COMPARED_FIELDS) }
          attempt_item_write(source[:fingerprint], state) do
            merged = @repo.merge_notice_into(source[:fingerprint], kept[:fingerprint], compared: compared)
            state[:merged_into][source[:fingerprint]] = kept[:fingerprint]
            state[:skipped] << source[:fingerprint]
            state[:counts][:merged] += 1
            remember_merge!(kept, source, merged)
            true
          end
        end

        def parent_decides?(source, kept)
          !mergeable_source?(source) || loses_edit?(source, kept) || loses_wording?(source, kept) ||
            answers_differ?(source, kept) || ticks_off_reminder?(source, kept)
        end

        # A merge keeps the other event's details, so a person decides when a parent
        # typed something else on this one.
        def loses_edit?(source, kept)
          Store::EditedFields.locked(source).any? do |field|
            (populated?(kept[field]) || source[field] == true) && kept[field] != source[field]
          end
        end

        # Only a parent says whether there is school, so only a parent can choose.
        def answers_differ?(source, kept)
          [source, kept].filter_map { |notice| notice[:no_school]&.to_s }.uniq.size > 1
        end

        # The kept event takes blank wording from the other, but not against a
        # parent who unticked it or cleared their own.
        def loses_wording?(source, kept)
          populated?(source[:own_action]) && source[:own_action] != kept[:own_action] &&
            Store::EditedFields.locked(kept).intersect?(%i[action_required own_action])
        end

        # The store refuses this merge, so a parent is asked instead.
        def ticks_off_reminder?(source, kept)
          populated?(source[:to_do_done_at]) && !populated?(kept[:to_do_done_at]) && FieldLookup.reminder?(kept)
        end

        # Later copies are compared with the event as it is now, and with every
        # copy that has been merged into it, or into one of those.
        def remember_merge!(kept, source, merged)
          matched_items = [*kept[:matched_items], source, *source[:matched_items]]
          kept.replace(merged.merge(matched_items: matched_items))
        end

        def flag_possible_duplicate(source, kept, state)
          # Conditional write (#15): applied only when the freshly read
          # notice is still pending and unlinked, so a stale Decisions
          # snapshot cannot annotate a concurrently approved notice.
          attempt_item_write(source[:fingerprint], state) do
            applied = @repo.flag_notice_possible_duplicate_if_pending_unlinked(
              source[:fingerprint],
              target_fingerprint: kept[:fingerprint], target_title: kept[:title],
              compared: source.slice(*COMPARED_FIELDS)
            )
            state[:counts][:flagged] += 1 if applied
            applied
          end
        end

        def skip_routine_overlap(source, state)
          # Conditional write (#15): never clobbers a notice approved and
          # calendar-linked after the sweep snapshot was taken.
          attempt_item_write(source[:fingerprint], state) do
            applied = @repo.skip_notice_if_pending_unlinked(
              source[:fingerprint], compared: source.slice(*COMPARED_FIELDS)
            )
            if applied
              state[:skipped] << source[:fingerprint]
              state[:counts][:routine_overlaps] += 1
            end
            applied
          end
        end

        def resolve_target_fp(fingerprint, merged_into)
          current = fingerprint
          visited = Set.new
          current = merged_into[current] while merged_into.key?(current) && visited.add?(current)
          current
        end

        def find_candidate(shortlist, picked_id)
          return nil if picked_id.nil? || picked_id == DedupPolicy::NEW_ITEM_CHOICE_ID

          shortlist.find { |cand| cand[:id] == picked_id }
        end
      end
    end
  end
end
