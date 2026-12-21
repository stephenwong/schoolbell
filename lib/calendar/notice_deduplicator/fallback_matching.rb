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
          outcome = @fallback.decide_event(source, notice_cands, routine_cands)
          case outcome[:action]
          when :routine_overlap
            [find_by_fp(shortlist, :routine, outcome[:matched_fingerprint]), DuplicateMatcherFallback::HIGH_OVERLAP]
          when :merge
            [find_by_fp(shortlist, :event, outcome[:matched_fingerprint]), DuplicateMatcherFallback::HIGH_OVERLAP]
          when :possible_duplicate
            [find_by_fp(shortlist, :event, outcome[:matched_fingerprint]), DuplicateMatcherFallback::MED_OVERLAP]
          else
            [nil, 0.0]
          end
        end

        def find_by_fp(shortlist, kind, fingerprint)
          shortlist.find { |c| c[:kind] == kind && c[:item][:fingerprint] == fingerprint }
        end
      end
    end
  end
end
