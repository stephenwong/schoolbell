# frozen_string_literal: true

require_relative "../dedup_policy"
require_relative "../deduper"
require_relative "../../field_lookup"

module SchoolBell
  module Dedup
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
                           .to_set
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
            questions[DedupPolicy.answer_key(id, "rel")] = relevance_question(id, kind)
            questions[DedupPolicy.answer_key(id, "dup")] = choice_question(id, kind, shortlist) if shortlist.any?
            @enricher.add_questions(questions, id, item) if kind == :event
            { id: id, item: item, shortlist: shortlist }
          end
        end

        # The item date is parsed once and threaded through both the
        # candidate window and the shared ranker (nil for routines, #51).
        def shortlist_for(item, kind, cand_map)
          start_date = kind == :event ? FieldLookup.non_empty_str(item, :start_date) : nil
          target_date = @fallback.parse_date(start_date)
          cands = cand_map[:routines].select { |entry| Deduper.running_on?(entry[:cand], start_date) }
          if kind == :event
            cands = cand_map[:notices].select do |entry|
              @fallback.within_window?(target_date, entry[:cand][:start_date])
            end + cands
          end
          projected = cands.map do |entry|
            cand = entry[:cand]
            { entry: entry, title: cand[:title], status: cand[:status], start_date: cand[:start_date] }
          end
          ranked = DedupPolicy.rank_shortlist(
            projected,
            target_tokens: @fallback.normalize_title_tokens(FieldLookup.field(item, :title)),
            target_date: target_date, fallback: @fallback
          )
          ranked.map { |proj| proj[:entry] }.first(DedupPolicy::SHORTLIST_LIMIT)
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
          criteria[DedupPolicy::NEW_ITEM_CHOICE_ID] = "None of the above — this is a distinct new #{kind}"
          question = "Which existing item does #{kind} #{id} duplicate or refer to?"
          question += " #{DedupPolicy::ROUTINE_NEWS_HINT}" if kind == :event
          { type: "choice", instructions: question, criteria: criteria }
        end

        # Shared {id, kind, title, year_groups} base (#53); callers pass
        # precomputed values, preserving each summarizer's normalization
        # point (item fields normalized here, candidate fields as indexed).
        def summary_base(id, kind_str, title, year_groups)
          { id: id, kind: kind_str, title: title, year_groups: year_groups }
        end

        def summarize_item(id, item, kind)
          summary_base(id, kind.to_s, FieldLookup.field(item, :title).to_s,
                       @fallback.normalize_years(FieldLookup.field(item, :year_groups))).tap do |summary|
            if kind == :event
              @enricher.append_event_summary(summary, item)
            else
              summary[:days_of_week] = @fallback.normalize_days(FieldLookup.field(item, :days_of_week))
            end
          end
        end

        def summarize_candidate(id, cand)
          summary_base(id, cand[:kind].to_s, cand[:title], cand[:year_groups]).tap do |summary|
            summary.merge!(cand.slice(:start_date, :start_time).compact) if cand[:kind] == :event
            summary[:days_of_week] = cand[:days_of_week] if cand[:kind] == :routine
          end
        end
      end
    end
  end
end
