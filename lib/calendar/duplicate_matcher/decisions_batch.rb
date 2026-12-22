# frozen_string_literal: true

require_relative "../field_lookup"

module SchoolBell
  module Calendar
    class DuplicateMatcher
      module DuplicateMatcherDecisionsBatch
        private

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
              cand_map[:notices].select do |entry|
                within_window?(date, entry[:cand][:start_date])
              end + cand_map[:routines]
            else
              cand_map[:routines]
            end
          rank_shortlist(item, kind, cands).first(DuplicateMatcher::MAX_CHOICE_OPTIONS - 1)
        end

        def rank_shortlist(item, kind, cands)
          item_tokens = @fallback.normalize_title_tokens(FieldLookup.field(item, :title))
          target_date = kind == :event ? @fallback.parse_date(FieldLookup.non_empty_str(item, :start_date)) : nil
          cands.each_with_index
               .sort_by { |entry, idx| shortlist_rank_key(entry, idx, item_tokens, target_date) }.map(&:first)
        end

        def shortlist_rank_key(entry, idx, item_tokens, target_date)
          cand = entry[:cand]
          similarity = @fallback.token_similarity(item_tokens, @fallback.normalize_title_tokens(cand[:title]))
          approved_rank = cand[:status] == "approved" ? 0 : 1
          [-similarity, approved_rank, date_distance(target_date, cand[:start_date]), idx]
        end

        def date_distance(target_date, candidate_date_str)
          cand_date = target_date && @fallback.parse_date(candidate_date_str.to_s)
          cand_date ? (target_date - cand_date).abs : Float::INFINITY
        end

        def within_window?(target_date, candidate_date_str)
          @fallback.within_window?(target_date, candidate_date_str)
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
      end
    end
  end
end
