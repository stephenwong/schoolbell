# frozen_string_literal: true

require_relative "../duplicate_matcher"

module SchoolBell
  module Calendar
    class NoticeDeduplicator
      module BatchBuilder
        CANDIDATE_WINDOW_DAYS = DuplicateMatcher::CANDIDATE_WINDOW_DAYS
        MAX_CHOICE_OPTIONS = DuplicateMatcher::MAX_CHOICE_OPTIONS

        private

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
          rank_shortlist(notice, earlier + cand_map[:routines]).first(MAX_CHOICE_OPTIONS - 1)
        end

        # Rank notices and routines jointly before truncating to the
        # choice-capacity limit (#33 deduper site): title-token similarity
        # desc, approved tie-break, date proximity, then original index.
        # Mirrors DuplicateMatcherDecisionsBatch#rank_shortlist for the
        # deduper candidate shape {id:, kind:, idx:, item:}.
        def rank_shortlist(notice, cands)
          item_tokens = @fallback.normalize_title_tokens(notice[:title])
          target_date = @fallback.parse_date(notice[:start_date].to_s)
          cands.each_with_index
               .sort_by { |cand, idx| shortlist_rank_key(cand, idx, item_tokens, target_date) }
               .map(&:first)
        end

        def shortlist_rank_key(cand, idx, item_tokens, target_date)
          item = cand[:item]
          similarity = @fallback.token_similarity(item_tokens, @fallback.normalize_title_tokens(item[:title]))
          approved_rank = item[:status] == "approved" ? 0 : 1
          [-similarity, approved_rank, date_distance(target_date, item[:start_date]), idx]
        end

        def date_distance(target_date, candidate_date_str)
          cand_date = target_date && @fallback.parse_date(candidate_date_str.to_s)
          cand_date ? (target_date - cand_date).abs : Float::INFINITY
        end

        def within_window?(target_date, candidate_date_str)
          @fallback.within_window?(target_date, candidate_date_str)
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
      end
    end
  end
end
