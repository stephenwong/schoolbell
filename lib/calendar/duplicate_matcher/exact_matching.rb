# frozen_string_literal: true

require_relative "../deduper"
require_relative "../field_lookup"

module SchoolBell
  module Calendar
    class DuplicateMatcher
      module DuplicateMatcherExactMatching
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
              start_time: FieldLookup.non_empty_str(item, :start_time),
              source_quote: FieldLookup.non_empty_str(item, :source_quote),
              mentions: FieldLookup.field(item, :mentions),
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

        def partition_deterministic_events(items, notice_index, matched_out)
          candidates = active_candidate_index(notice_index).values
          Array(items).each_with_object([]) do |item, unmatched|
            match, _score = @fallback.deterministic_event_match(item, candidates)
            if match
              matched_out << { event: item, fingerprint: match[:fingerprint], action: :merge }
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
      end
    end
  end
end
