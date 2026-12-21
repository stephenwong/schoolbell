# frozen_string_literal: true

module SchoolBell
  module Calendar
    class NoticeDeduplicator
      module FallbackMatching
        private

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
      end
    end
  end
end
