# frozen_string_literal: true

require "date"
require "digest"
require_relative "../extraction/decisions_client"
require_relative "../ingestion/quota_breaker"
require_relative "decision_enricher"
require_relative "deduper"
require_relative "duplicate_matcher/fallback"
require_relative "duplicate_matcher/logging"
require_relative "field_lookup"

module SchoolBell
  module Calendar
    class DuplicateMatcher # rubocop:disable Metrics/ClassLength
      AUTO_MERGE_THRESHOLD = 0.85
      POSSIBLE_DUP_THRESHOLD = 0.45
      DROP_RELEVANCE_THRESHOLD = 0.35
      REVIEW_RELEVANCE_THRESHOLD = 0.70
      CANDIDATE_WINDOW_DAYS = 30
      MAX_CHOICE_OPTIONS = 250

      def initialize(decisions_client: nil, enabled: true, logger: nil,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @decisions_client = decisions_client
        @enabled = enabled
        @logger = logger
        @clock = clock
        @matcher_logger = DuplicateMatcherLogger.new(logger)
        @fallback = DuplicateMatcherFallback.new
        @enricher = DecisionEnricher.new
      end

      def self.routine_fingerprint(routine)
        data = routine || {}
        title = FieldLookup.field(data, :title).to_s.strip.downcase
        year_groups = Array(FieldLookup.field(data, :year_groups))
                      .map { |yr| yr.to_s.strip }.reject(&:empty?).sort.join(",")
        days_of_week = Array(FieldLookup.field(data, :days_of_week))
                       .map { |day| day.to_s.strip.upcase }.reject(&:empty?).sort.join(",")
        Digest::SHA256.hexdigest("routine:#{title}:#{year_groups}:#{days_of_week}")
      end

      def match_all(events:, routines:, existing_notices:, existing_routines:, deadline: nil)
        notice_index = index_items(existing_notices, :event)
        routine_index = index_items(existing_routines, :routine)
        result = { events: [], routines: [], dropped: [] }

        consolidated_events = consolidate_events(events)
        unmatched_events = partition_exact(consolidated_events, notice_index, :event, result[:events])
        unmatched_routines = partition_exact(routines, routine_index, :routine, result[:routines])
        return result if unmatched_events.empty? && unmatched_routines.empty?

        candidate_notices = active_candidate_index(notice_index)
        candidate_routines = active_routine_index(routine_index)
        if @enabled && @decisions_client
          resolve_with_decisions(unmatched_events, unmatched_routines, candidate_notices, candidate_routines, result,
                                 deadline: deadline)
        else
          @fallback.resolve(unmatched_events, unmatched_routines, candidate_notices.values,
                            candidate_routines.values, result)
        end
        result
      end

      private

      def index_items(items, kind)
        Array(items).each_with_object({}) do |item, idx|
          fp = FieldLookup.non_empty_str(item, :fingerprint) || compute_fingerprint(item, kind)
          idx[fp] = {
            kind: kind,
            fingerprint: fp,
            title: FieldLookup.field(item, :title).to_s,
            status: FieldLookup.non_empty_str(item, :status),
            merged_into: FieldLookup.non_empty_str(item, :merged_into),
            start_date: FieldLookup.non_empty_str(item, :start_date),
            days_of_week: @fallback.normalize_days(FieldLookup.field(item, :days_of_week)),
            year_groups: @fallback.normalize_years(FieldLookup.field(item, :year_groups))
          }
        end
      end

      def active_candidate_index(notice_index)
        notice_index.reject { |_fp, cand| %w[merged skipped].include?(cand[:status]) }
      end

      def active_routine_index(routine_index)
        routine_index.reject { |_fp, cand| cand[:status] == "skipped" }
      end

      def compute_fingerprint(item, kind)
        kind == :event ? Deduper.fingerprint(item) : self.class.routine_fingerprint(item)
      end

      def consolidate_events(events)
        Array(events).each_with_object([]) do |item, groups|
          match_idx = groups.index { |existing| same_batch_event?(existing, item) }
          if match_idx
            groups[match_idx] = merge_event_items(groups[match_idx], item)
          else
            groups << attach_initial_mention(item)
          end
        end
      end

      def same_batch_event?(item_a, item_b)
        date_a = FieldLookup.non_empty_str(item_a, :start_date)
        date_b = FieldLookup.non_empty_str(item_b, :start_date)
        return false if date_a.nil? || date_a != date_b

        return true if Deduper.canonical_key(item_a) == Deduper.canonical_key(item_b)

        tokens_a = @fallback.normalize_title_tokens(FieldLookup.field(item_a, :title))
        tokens_b = @fallback.normalize_title_tokens(FieldLookup.field(item_b, :title))
        @fallback.token_similarity(tokens_a, tokens_b) >= DuplicateMatcherFallback::HIGH_OVERLAP
      end

      def attach_initial_mention(item)
        quote = FieldLookup.non_empty_str(item, :source_quote)
        return item unless quote

        item.merge("mentions" => [build_mention(item, quote)])
      end

      def merge_event_items(target, incoming)
        merged = target.dup
        merge_blank_fields!(merged, incoming)
        merged["all_day"] = false if FieldLookup.non_empty_str(merged, "start_time")
        merged["source_quote"] = richer_quote(merged, incoming)
        years = union_year_groups(merged, incoming)
        merged["year_groups"] = years if years.any?
        merged["mentions"] = merge_mentions(merged, incoming)
        merged
      end

      def merge_blank_fields!(merged, incoming)
        %w[start_time end_time location action_required deadline section_name].each do |field|
          inc = FieldLookup.non_empty_str(incoming, field)
          merged[field] = inc if FieldLookup.non_empty_str(merged, field).nil? && inc
        end
        merge_end_date!(merged, incoming)
      end

      def merge_end_date!(merged, incoming)
        return unless FieldLookup.non_empty_str(merged, "end_date").nil?

        start_date = FieldLookup.non_empty_str(merged, "start_date")
        inc = FieldLookup.non_empty_str(incoming, "end_date")
        return unless start_date && inc && inc >= start_date

        merged["end_date"] = inc
      end

      def richer_quote(merged, incoming)
        cur_quote = FieldLookup.non_empty_str(merged, "source_quote")
        inc_quote = FieldLookup.non_empty_str(incoming, "source_quote")
        return inc_quote if inc_quote && (cur_quote.nil? || inc_quote.length > cur_quote.length)

        cur_quote
      end

      def union_year_groups(merged, incoming)
        (Array(FieldLookup.field(merged, :year_groups)) + Array(FieldLookup.field(incoming, :year_groups)))
          .map { |y| y.to_s.strip }.reject(&:empty?).uniq
      end

      def merge_mentions(target, incoming)
        existing = Array(FieldLookup.field(target, :mentions))
        inc_quote = FieldLookup.non_empty_str(incoming, :source_quote)
        list = existing.dup
        list << build_mention(incoming, inc_quote) if inc_quote
        list.uniq { |m| Deduper.normalize_title(m[:quote] || m["quote"]) }.first(5)
      end

      def build_mention(item, quote)
        {
          quote: quote,
          section_name: FieldLookup.non_empty_str(item, :section_name)
        }.compact
      end

      def partition_exact(items, index, kind, matched_out)
        canonical_index = kind == :event ? build_canonical_index(index) : {}
        Array(items).each_with_object([]) do |item, unmatched|
          fp = compute_fingerprint(item, kind)
          if index.key?(fp)
            target_fp = resolve_exact_target(index[fp], index)
            matched_out << { kind => item, fingerprint: target_fp, action: :merge }
          elsif kind == :event && (canon_fp = canonical_index[Deduper.canonical_key(item)])
            matched_out << { kind => item, fingerprint: canon_fp, action: :merge }
          else
            unmatched << item
          end
        end
      end

      def resolve_exact_target(entry, index)
        visited = {}
        current = entry
        loop do
          return current[:fingerprint] unless current[:status] == "merged"
          return current[:fingerprint] if visited[current[:fingerprint]]

          visited[current[:fingerprint]] = true
          next_fp = current[:merged_into]
          return current[:fingerprint] if next_fp.nil?
          return next_fp unless index.key?(next_fp)

          current = index[next_fp]
        end
      end

      def build_canonical_index(notice_index)
        active = active_candidate_index(notice_index)
        active.values.sort_by { |c| c[:status] == "approved" ? 0 : 1 }.each_with_object({}) do |cand, map|
          key = Deduper.canonical_key(cand)
          next if key[0].empty? || key[1].empty?

          map[key] ||= cand[:fingerprint]
        end
      end

      # rubocop:disable-next Metrics/ParameterLists
      def resolve_with_decisions(unmatched_events, unmatched_routines, notice_index, routine_index, result,
                                 deadline: nil)
        if deadline && (@clock.call >= deadline)
          raise Extraction::DecisionError, "Decisions API skipped due to deadline"
        end

        batch = build_batch(unmatched_events, unmatched_routines, notice_index, routine_index)
        answers = if deadline
                    @decisions_client.decide(input: batch[:input], questions: batch[:questions], deadline: deadline)
                  else
                    @decisions_client.decide(input: batch[:input], questions: batch[:questions])
                  end
        apply_answers(batch[:event_entries], :event, answers, result)
        apply_answers(batch[:routine_entries], :routine, answers, result)
        @matcher_logger.log_match(unmatched_events, unmatched_routines, batch, result)
      rescue Extraction::DecisionError, Ingestion::QuotaError => e
        @matcher_logger.log_fallback(e, unmatched_events, unmatched_routines)
        @fallback.resolve(unmatched_events, unmatched_routines, notice_index.values, routine_index.values, result)
      end

      def build_batch(unmatched_events, unmatched_routines, notice_index, routine_index)
        cand_map = build_candidate_map(notice_index, routine_index)
        questions = {}
        event_entries = build_item_entries(unmatched_events, :event, "e", cand_map, questions)
        routine_entries = build_item_entries(unmatched_routines, :routine, "r", cand_map, questions)
        referenced_ids = (event_entries + routine_entries)
                         .flat_map { |entry| entry[:shortlist].map { |cand| cand[:id] } }
        candidates = cand_map[:summaries].select { |summary| referenced_ids.include?(summary[:id]) }

        {
          input: {
            new_events: event_entries.map { |entry| summarize_item(entry[:id], entry[:item], :event) },
            new_routines: routine_entries.map { |entry| summarize_item(entry[:id], entry[:item], :routine) },
            candidates: candidates
          },
          questions: questions, event_entries: event_entries, routine_entries: routine_entries
        }
      end

      def build_candidate_map(notice_index, routine_index)
        notice_cands = map_candidates(notice_index.values, "n")
        routine_cands = map_candidates(routine_index.values, "x")
        { notices: notice_cands, routines: routine_cands,
          summaries: (notice_cands + routine_cands).map { |entry| entry[:summary] } }
      end

      def map_candidates(candidates, prefix)
        candidates.each_with_index.map do |cand, idx|
          id = "#{prefix}#{idx}"
          { id: id, cand: cand, summary: summarize_candidate(id, cand) }
        end
      end

      def build_item_entries(items, kind, prefix, cand_map, questions)
        items.each_with_index.map do |item, idx|
          id = "#{prefix}#{idx}"
          shortlist = shortlist_for(item, kind, cand_map)
          questions["#{id}_rel"] = relevance_question(id, kind)
          questions["#{id}_dup"] = choice_question(id, kind, shortlist) if shortlist.any?
          @enricher.add_questions(questions, id, item) if kind == :event
          { id: id, item: item, shortlist: shortlist }
        end
      end

      def shortlist_for(item, kind, cand_map)
        cands =
          if kind == :event
            date = @fallback.parse_date(FieldLookup.non_empty_str(item, :start_date))
            cand_map[:notices].select { |entry| within_window?(date, entry[:cand][:start_date]) } + cand_map[:routines]
          else
            cand_map[:routines]
          end
        cands.first(MAX_CHOICE_OPTIONS - 1)
      end

      def within_window?(target_date, candidate_date_str)
        cand_date = target_date && @fallback.parse_date(candidate_date_str)
        cand_date ? (target_date - cand_date).abs <= CANDIDATE_WINDOW_DAYS : false
      end

      def relevance_question(id, kind)
        {
          type: "noul",
          instructions: "Is #{kind} #{id} a genuine upcoming school event or student routine for families " \
                        "(vs. sponsor ad, canteen/volunteer roster, or past-event recap)?"
        }
      end

      def choice_question(id, kind, shortlist)
        criteria = shortlist.to_h { |entry| [entry[:id], entry[:cand][:title]] }
        criteria["new_item"] = "None of the above — this is a distinct new #{kind}"
        { type: "choice", instructions: "Which existing item does #{kind} #{id} duplicate or refer to?",
          criteria: criteria }
      end

      def apply_answers(entries, kind, answers, result)
        entries.each do |entry|
          item = entry[:item]
          rel_score = @enricher.extract_noul_score(answers["#{entry[:id]}_rel"])
          if drop_for_relevance?(rel_score)
            next result[:dropped] << @fallback.drop_entry(kind.to_s, item, "low_relevance", rel_score, nil)
          end

          item = item.merge("needs_review" => true) if review_for_relevance?(rel_score)
          item = @enricher.apply_event(item, entry[:id], answers) if kind == :event
          apply_item_choice(item, kind, entry, answers, result)
        end
      end

      def apply_item_choice(item, kind, entry, answers, result)
        picked_id, prob = @enricher.extract_duplicate_choice(answers["#{entry[:id]}_dup"])
        matched = find_shortlist_candidate(entry[:shortlist], picked_id)
        return record_matched_choice(item, kind, matched, prob, result) if matched && prob >= AUTO_MERGE_THRESHOLD

        if kind == :event && matched && matched[:kind] == :event && prob >= POSSIBLE_DUP_THRESHOLD
          return result[:events] << possible_duplicate_entry(item, matched)
        end

        item = @enricher.apply_routine_check(item, answers["#{entry[:id]}_rtn"]) if kind == :event
        bucket = kind == :event ? :events : :routines
        result[bucket] << { kind => item, fingerprint: compute_fingerprint(item, kind), action: :new }
      end

      def record_matched_choice(item, kind, matched, prob, result)
        if kind == :event && matched[:kind] == :routine
          return result[:dropped] << @fallback.drop_entry("event", item, "routine_overlap", prob, matched[:fingerprint])
        end

        bucket = kind == :event ? :events : :routines
        result[bucket] << { kind => item, fingerprint: matched[:fingerprint], action: :merge }
      end

      def possible_duplicate_entry(item, matched)
        tagged = item.merge(
          "possible_duplicate_of" => matched[:fingerprint],
          "possible_duplicate_title" => matched[:title]
        )
        { event: tagged, fingerprint: Deduper.fingerprint(item), action: :possible_duplicate }
      end

      def drop_for_relevance?(score)
        !score.nil? && score < DROP_RELEVANCE_THRESHOLD
      end

      def review_for_relevance?(score)
        !score.nil? && score >= DROP_RELEVANCE_THRESHOLD && score < REVIEW_RELEVANCE_THRESHOLD
      end

      def find_shortlist_candidate(shortlist, picked_id)
        return nil if picked_id.nil? || picked_id == "new_item"

        shortlist.find { |entry| entry[:id] == picked_id }&.fetch(:cand)
      end

      def summarize_item(id, item, kind)
        { id: id, kind: kind.to_s, title: FieldLookup.field(item, :title).to_s,
          year_groups: @fallback.normalize_years(FieldLookup.field(item, :year_groups)) }.tap do |summary|
          if kind == :event
            @enricher.append_event_summary(summary, item)
          else
            summary[:days_of_week] = @fallback.normalize_days(FieldLookup.field(item, :days_of_week))
          end
        end
      end

      def summarize_candidate(id, cand)
        { id: id, kind: cand[:kind].to_s, title: cand[:title], year_groups: cand[:year_groups] }.tap do |summary|
          summary[:start_date] = cand[:start_date] if cand[:kind] == :event
          summary[:days_of_week] = cand[:days_of_week] if cand[:kind] == :routine
        end
      end
    end # rubocop:enable Metrics/ClassLength
  end
end
