# frozen_string_literal: true

require_relative "../dedup_policy"
require_relative "../field_lookup"

module SchoolBell
  module Calendar
    class NoticeDeduplicator
      module Resolution # rubocop:disable Metrics/ModuleLength
        AUTO_MERGE_THRESHOLD = DedupPolicy::AUTO_MERGE_THRESHOLD
        POSSIBLE_DUP_THRESHOLD = DedupPolicy::POSSIBLE_DUP_THRESHOLD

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
          state = { merged_into: {}, skipped: Set.new, counts: counts }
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
          return skip_routine_overlap(source, state) if cand[:kind] == :routine && score >= auto_threshold
          return if cand[:kind] == :routine

          target_fp = resolve_target_fp(cand[:item][:fingerprint], state[:merged_into])
          return if target_fp == source[:fingerprint] || state[:skipped].include?(target_fp)

          if score >= auto_threshold
            merge_duplicate(source, target_fp, state)
          elsif score >= flag_threshold
            flag_possible_duplicate(source, target_fp, cand, state)
          end
        end

        # Pending + calendar-unlinked per the shared store predicate
        # (CollectionHelpers#calendar_linked?): a detached notice keeps a
        # stale cal_event_id but is no longer linked, so it is mergeable
        # again (#88 deduper prong).
        def mergeable_source?(notice)
          notice[:status] == "pending" && !calendar_linked?(notice)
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
        def attempt_item_write(fingerprint)
          yield
        rescue StandardError => e
          log_item_failure(fingerprint, e)
          false
        end

        def merge_duplicate(source, target_fp, state)
          return unless mergeable_source?(source)

          attempt_item_write(source[:fingerprint]) do
            @repo.merge_notice_into(source[:fingerprint], target_fp)
            state[:merged_into][source[:fingerprint]] = target_fp
            state[:skipped] << source[:fingerprint]
            state[:counts][:merged] += 1
            true
          end
        end

        def flag_possible_duplicate(source, target_fp, cand, state)
          # Conditional write (#15): applied only when the freshly read
          # notice is still pending and unlinked, so a stale Decisions
          # snapshot cannot annotate a concurrently approved notice.
          attempt_item_write(source[:fingerprint]) do
            applied = @repo.flag_notice_possible_duplicate_if_pending_unlinked(
              source[:fingerprint], target_fingerprint: target_fp, target_title: cand[:item][:title]
            )
            state[:counts][:flagged] += 1 if applied
            applied
          end
        end

        def skip_routine_overlap(source, state)
          # Conditional write (#15): never clobbers a notice approved and
          # calendar-linked after the sweep snapshot was taken.
          attempt_item_write(source[:fingerprint]) do
            applied = @repo.skip_notice_if_pending_unlinked(source[:fingerprint])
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
