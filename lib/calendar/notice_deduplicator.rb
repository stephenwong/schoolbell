# frozen_string_literal: true

require_relative "../extraction/decisions_client"
require_relative "../ingestion/quota_breaker"
require_relative "decision_enricher"
require_relative "duplicate_matcher"

module SchoolBell
  module Calendar
    class NoticeDeduplicator # rubocop:disable Metrics/ClassLength
      DETAIL_FIELDS = %i[start_time end_time location action_required deadline].freeze
      AUTO_MERGE_THRESHOLD = DuplicateMatcher::AUTO_MERGE_THRESHOLD
      POSSIBLE_DUP_THRESHOLD = DuplicateMatcher::POSSIBLE_DUP_THRESHOLD
      CANDIDATE_WINDOW_DAYS = DuplicateMatcher::CANDIDATE_WINDOW_DAYS
      MAX_CHOICE_OPTIONS = DuplicateMatcher::MAX_CHOICE_OPTIONS

      def initialize(repo:, decisions_client: nil, enabled: true, logger: nil)
        @repo = repo
        @decisions_client = decisions_client
        @enabled = enabled
        @logger = logger
        @fallback = DuplicateMatcherFallback.new
        @enricher = DecisionEnricher.new
      end

      def run
        counts = { merged: 0, routine_overlaps: 0, flagged: 0 }
        notices = active_notices_by_priority
        routines = @repo.list_routines.reject { |r| r[:status] == "skipped" }
        return counts if notices.size < 2 && routines.empty?

        notices = merge_exact_canonical!(notices, counts)
        return counts if notices.size < 2 && routines.empty?

        batch = build_batch(notices, routines)
        return counts if batch[:entries].empty?

        used_decisions = resolve_batch!(batch, counts)
        log_summary(counts, used_decisions: used_decisions)
        counts
      end

      private

      def merge_exact_canonical!(notices, counts)
        canonical_targets = {}
        state = { merged_into: {}, skipped: Set.new, counts: counts }

        notices.each_with_object([]) do |notice, remaining|
          key = Deduper.canonical_key(notice)
          target_fp = key[0].empty? || key[1].empty? ? nil : canonical_targets[key]

          if target_fp && mergeable_source?(notice)
            merge_duplicate(notice, target_fp, state)
          else
            canonical_targets[key] ||= notice[:fingerprint] unless key[0].empty? || key[1].empty?
            remaining << notice
          end
        end
      end

      def active_notices_by_priority
        @repo.list_notices
             .reject { |n| n[:status] == "skipped" }
             .sort_by { |n| priority_key(n) }
      end

      def priority_key(notice)
        status_rank = notice[:status] == "approved" ? 0 : 1
        detail_count = DETAIL_FIELDS.count { |field| populated?(notice[field]) }
        created = notice[:created_at]
        created_ts = if created.is_a?(Time) || created.is_a?(Numeric)
                       created.to_f
                     elsif created.respond_to?(:to_time)
                       created.to_time.to_f
                     else
                       Float::INFINITY
                     end
        [status_rank, -detail_count, created_ts, notice[:fingerprint].to_s]
      end

      def populated?(value)
        value == true || (!value.nil? && value != false && !value.to_s.strip.empty?)
      end

      def build_batch(notices, routines)
        cand_map = build_candidate_map(notices, routines)
        questions = {}
        entries = []

        notices.each_with_index do |notice, idx|
          next unless mergeable_source?(notice)

          shortlist = shortlist_for(notice, idx, cand_map)
          next if shortlist.empty?

          id = "p#{idx}"
          questions["#{id}_dup"] = choice_question(id, shortlist)
          entries << { id: id, notice: notice, shortlist: shortlist }
        end

        { input: build_input(entries, cand_map), questions: questions, entries: entries }
      end

      def build_candidate_map(notices, routines)
        notice_cands = notices.each_with_index.map do |notice, idx|
          id = "n#{idx}"
          { id: id, kind: :event, idx: idx, item: notice, summary: summarize_notice(id, notice) }
        end
        routine_cands = routines.each_with_index.map do |rt, idx|
          id = "x#{idx}"
          { id: id, kind: :routine, idx: idx, item: rt, summary: summarize_routine(id, rt) }
        end
        { notices: notice_cands, routines: routine_cands }
      end

      def shortlist_for(notice, idx, cand_map)
        date = @fallback.parse_date(notice[:start_date].to_s)
        earlier = cand_map[:notices].select { |c| c[:idx] < idx && within_window?(date, c[:item][:start_date]) }
        (earlier + cand_map[:routines]).first(MAX_CHOICE_OPTIONS - 1)
      end

      def within_window?(target_date, candidate_date_str)
        cand_date = target_date && @fallback.parse_date(candidate_date_str.to_s)
        cand_date ? (target_date - cand_date).abs <= CANDIDATE_WINDOW_DAYS : false
      end

      def choice_question(id, shortlist)
        criteria = shortlist.to_h { |cand| [cand[:id], cand[:item][:title].to_s] }
        criteria["new_item"] = "None of the above — this is a distinct event"
        { type: "choice", instructions: "Which existing item does pending event #{id} duplicate or refer to?",
          criteria: criteria }
      end

      def build_input(entries, cand_map)
        referenced_ids = entries.flat_map { |e| e[:shortlist].map { |c| c[:id] } }.to_set
        all_cands = (cand_map[:notices] + cand_map[:routines]).select { |c| referenced_ids.include?(c[:id]) }
        { pending_events: entries.map { |e| summarize_notice(e[:id], e[:notice]) },
          candidates: all_cands.map { |c| c[:summary] } }
      end

      def summarize_notice(id, notice)
        { id: id, kind: "event", title: notice[:title].to_s, start_date: notice[:start_date].to_s,
          year_groups: @fallback.normalize_years(notice[:year_groups]) }
      end

      def summarize_routine(id, routine)
        { id: id, kind: "routine", title: routine[:title].to_s,
          days_of_week: @fallback.normalize_days(routine[:days_of_week]),
          year_groups: @fallback.normalize_years(routine[:year_groups]) }
      end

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

      def best_fallback_match(source, shortlist)
        notice_cands = shortlist.select { |c| c[:kind] == :event }.map { |c| c[:item] }
        routine_cands = shortlist.select { |c| c[:kind] == :routine }.map do |c|
          c[:item].merge(
            days_of_week: @fallback.normalize_days(c[:item][:days_of_week]),
            year_groups: @fallback.normalize_years(c[:item][:year_groups])
          )
        end
        result = { events: [], routines: [], dropped: [] }
        @fallback.resolve([source], [], notice_cands, routine_cands, result)
        fallback_result_to_candidate(result, shortlist)
      end

      def fallback_result_to_candidate(result, shortlist)
        dropped = result[:dropped].first
        if dropped
          return [find_by_fp(shortlist, :routine, dropped[:matched_fingerprint]), DuplicateMatcherFallback::HIGH_OVERLAP]
        end

        ev = result[:events].first
        return [nil, 0.0] if ev.nil? || ev[:action] == :new

        target_fp = ev[:action] == :merge ? ev[:fingerprint] : ev[:event]["possible_duplicate_of"]
        score = ev[:action] == :merge ? DuplicateMatcherFallback::HIGH_OVERLAP : DuplicateMatcherFallback::MED_OVERLAP
        [find_by_fp(shortlist, :event, target_fp), score]
      end

      def find_by_fp(shortlist, kind, fingerprint)
        shortlist.find { |c| c[:kind] == kind && c[:item][:fingerprint] == fingerprint }
      end

      def log_summary(counts, used_decisions:)
        @logger&.info(
          event: "notices_deduplicated", message: "Deduplication sweep completed",
          **counts, used_decisions: used_decisions
        )
      end

      def log_fallback(error, pending_count)
        @logger&.warn(
          event: "dedup_sweep_fallback",
          message: "Decisions API failed during dedup sweep; falling back to Ruby matcher",
          error_class: error.class.name, error: error.message, pending_events: pending_count
        )
      end
    end # rubocop:enable Metrics/ClassLength
  end
end
