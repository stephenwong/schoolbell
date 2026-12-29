# frozen_string_literal: true

require_relative "../dedup_policy"
require_relative "../deduper"
require_relative "../../field_lookup"
require_relative "../../routine_days"

module SchoolBell
  module Dedup
    class NoticeDeduplicator
      module BatchBuilder
        private

        def build_batch(notices, routines)
          cand_map = build_candidate_map(notices, routines)
          questions = {}
          entries = []

          notices.each_with_index do |notice, idx|
            next unless pending_source?(notice)

            shortlist = shortlist_for(notice, idx, cand_map)
            next if shortlist.empty?

            id = "p#{idx}"
            questions[DedupPolicy.answer_key(id, "dup")] = choice_question(id, shortlist)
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

        # The notice date is parsed once and threaded through both the
        # candidate window and the shared ranker (#51). Ranking is joint
        # over earlier notices and routines before truncating to the
        # choice-capacity limit (#33 deduper site).
        def shortlist_for(notice, idx, cand_map)
          date = @fallback.parse_date(notice[:start_date].to_s)
          earlier = cand_map[:notices].select do |c|
            c[:idx] < idx && @fallback.within_window?(date, c[:item][:start_date])
          end
          running = cand_map[:routines].select { |c| may_remind?(notice, c[:item]) }
          projected = (earlier + running).map do |cand|
            item = cand[:item]
            { entry: cand, title: item[:title], status: item[:status], start_date: item[:start_date] }
          end
          ranked = DedupPolicy.rank_shortlist(
            projected,
            target_tokens: @fallback.normalize_title_tokens(notice[:title]),
            target_date: date, fallback: @fallback
          )
          ranked.map { |proj| proj[:entry] }.first(DedupPolicy::SHORTLIST_LIMIT)
        end

        # Nothing shows that an event without a date falls on a fortnightly or monthly routine.
        def may_remind?(notice, routine)
          date = notice[:start_date]
          Deduper.running_on?(routine, date) && (!date.to_s.empty? || RoutineDays.new(routine).weekly?)
        end

        def choice_question(id, shortlist)
          criteria = shortlist.to_h { |cand| [cand[:id], cand[:item][:title].to_s] }
          criteria[DedupPolicy::NEW_ITEM_CHOICE_ID] = "None of the above — this is a distinct event"
          { type: "choice", criteria: criteria,
            instructions: "Which existing item does pending event #{id} duplicate or refer to? " \
                          "#{DedupPolicy::ROUTINE_NEWS_HINT}" }
        end

        def build_input(entries, cand_map)
          referenced_ids = entries.flat_map { |e| e[:shortlist].map { |c| c[:id] } }.to_set
          all_cands = (cand_map[:notices] + cand_map[:routines]).select { |c| referenced_ids.include?(c[:id]) }
          { pending_events: entries.map { |e| summarize_notice(e[:id], e[:notice]) },
            candidates: all_cands.map { |c| c[:summary] } }
        end

        def summarize_notice(id, notice)
          { id: id, kind: "event", title: notice[:title].to_s, start_date: notice[:start_date].to_s,
            start_time: FieldLookup.non_empty_str(notice, :start_time),
            year_groups: @fallback.normalize_years(notice[:year_groups]) }.compact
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
