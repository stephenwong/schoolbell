# frozen_string_literal: true

require_relative "../duplicate_matcher"

module SchoolBell
  module Calendar
    class NoticeDeduplicator
      module Resolution
        AUTO_MERGE_THRESHOLD = DuplicateMatcher::AUTO_MERGE_THRESHOLD
        POSSIBLE_DUP_THRESHOLD = DuplicateMatcher::POSSIBLE_DUP_THRESHOLD

        private

        def resolve_batch!(batch, counts)
          if @enabled && @decisions_client
            answers = @decisions_client.decide(input: batch[:input], questions: batch[:questions])
            apply_entries(batch[:entries], counts, :decisions, answers)
            true
          else
            apply_entries(batch[:entries], counts, :fallback)
            false
          end
        rescue Extraction::DecisionError, Ingestion::QuotaError => e
          log_fallback(e, batch[:entries].size)
          apply_entries(batch[:entries], counts, :fallback)
          false
        end

        def apply_entries(entries, counts, mode, answers = nil)
          state = { merged_into: {}, skipped: Set.new, counts: counts }
          thresholds = if mode == :decisions
                         [AUTO_MERGE_THRESHOLD, POSSIBLE_DUP_THRESHOLD]
                       else
                         [DuplicateMatcherFallback::HIGH_OVERLAP, DuplicateMatcherFallback::MED_OVERLAP]
                       end
          entries.each do |entry|
            source = entry[:notice]
            next if state[:skipped].include?(source[:fingerprint])

            cand, score = match_for_entry(entry, mode, answers)
            apply_match(source, cand, score, state, thresholds) if cand
          end
        end

        def match_for_entry(entry, mode, answers)
          if mode == :decisions
            picked_id, prob = @enricher.extract_duplicate_choice(answers["#{entry[:id]}_dup"])
            [find_candidate(entry[:shortlist], picked_id), prob]
          else
            best_fallback_match(entry[:notice], entry[:shortlist])
          end
        end

        def apply_match(source, cand, score, state, thresholds)
          auto_th, flag_th = thresholds
          return skip_routine_overlap(source, state) if cand[:kind] == :routine && score >= auto_th
          return if cand[:kind] == :routine

          target_fp = resolve_target_fp(cand[:item][:fingerprint], state[:merged_into])
          return if target_fp == source[:fingerprint] || state[:skipped].include?(target_fp)

          if score >= auto_th
            merge_duplicate(source, target_fp, state)
          elsif score >= flag_th
            @repo.flag_notice_possible_duplicate(
              source[:fingerprint], target_fingerprint: target_fp, target_title: cand[:item][:title]
            )
            state[:counts][:flagged] += 1
          end
        end

        def mergeable_source?(notice)
          notice[:status] == "pending" && notice[:cal_event_id].to_s.strip.empty?
        end

        def merge_duplicate(source, target_fp, state)
          return unless mergeable_source?(source)

          @repo.merge_notice_into(source[:fingerprint], target_fp)
          state[:merged_into][source[:fingerprint]] = target_fp
          state[:skipped] << source[:fingerprint]
          state[:counts][:merged] += 1
        end

        def skip_routine_overlap(source, state)
          @repo.update_notice_sync(source[:fingerprint], status: "skipped")
          state[:skipped] << source[:fingerprint]
          state[:counts][:routine_overlaps] += 1
        end

        def resolve_target_fp(fingerprint, merged_into)
          current = fingerprint
          visited = Set.new
          current = merged_into[current] while merged_into.key?(current) && visited.add?(current)
          current
        end

        def find_candidate(shortlist, picked_id)
          return nil if picked_id.nil? || picked_id == "new_item"

          shortlist.find { |cand| cand[:id] == picked_id }
        end
      end
    end
  end
end
