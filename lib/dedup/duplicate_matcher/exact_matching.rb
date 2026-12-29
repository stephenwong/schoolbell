# frozen_string_literal: true

require_relative "../deduper"
require_relative "../dedup_policy"
require_relative "../../field_lookup"
require_relative "../../year_groups"

module SchoolBell
  module Dedup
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
              end_date: FieldLookup.non_empty_str(item, :end_date),
              start_time: FieldLookup.non_empty_str(item, :start_time),
              location: FieldLookup.non_empty_str(item, :location),
              source_quote: FieldLookup.non_empty_str(item, :source_quote),
              mentions: FieldLookup.field(item, :mentions),
              days_of_week: @fallback.normalize_days(FieldLookup.field(item, :days_of_week)),
              year_groups: @fallback.normalize_years(FieldLookup.field(item, :year_groups)),
              **RoutineDays::PATTERN_FIELDS.to_h { |field| [field, FieldLookup.field(item, field)] },
              edited: Array(FieldLookup.field(item, :edited_fields)).intersect?(%w[year_groups days_of_week]),
              matched_items: []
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
          canonical_index = kind == :event ? build_canonical_index(index) : build_routine_canonical_index(index)
          items = with_own_rooms(items, index, canonical_index) if kind == :event
          Array(items).each_with_object([]) do |item, unmatched|
            same_name = canonical_targets(item, kind, canonical_index)
            target = same_id_target(item, kind, index)
            target = same_name.first || target if target.nil? || target[:status] == "skipped"
            # The copy of a routine that is in the calendar gets the news, even if another has this ID.
            target = DedupPolicy.approved_first_ordered([target, *same_name]).first if target && kind == :routine
            if target
              widen_dates!(target, item) if kind == :routine
              matched_out << merge_entry(kind, item, target, among: same_name)
            else
              unmatched << item
            end
          end
        end

        # A general mention makes the event for every child, but one year group's room is
        # only for the years named with it. A saved event somewhere else only gets what
        # the general mention says itself.
        def with_own_rooms(items, index, canonical_index)
          Array(items).flat_map do |item|
            general = general_mention(item)
            # An ID made with the listed years may belong to one year group's own card.
            next [item] if general.nil? || saved_id(item.except("listed_year_groups"), :event, index)

            # Two year groups that each have a saved card only get their own news.
            named = item["combined"].reject { |mention| Deduper.for_every_child?(mention) }
            cards = named.flat_map { |mention| canonical_targets(mention, :event, canonical_index).first(1) }
            next item["combined"] if @fallback.several_sessions?(cards)

            own = item.merge("year_groups" => years_mentioned(item))
            own_room = FieldLookup.field(general, :location) != FieldLookup.field(item, :location)
            elsewhere = own_room && same_name_events(item, canonical_index).any? do |cand|
              Deduper.for_every_child?(cand) && @fallback.another_room?(own, cand)
            end
            elsewhere ? [general, own] : [with_session_years(item, canonical_index)]
          end
        end

        # The years named beside a general mention still say which saved session it is.
        def with_session_years(item, canonical_index)
          named = with_named_years(item)
          fitting = canonical_targets(item, :event, canonical_index)
          fitting.any? { |saved| @fallback.same_session?(named, saved) } ? named : item
        end

        def general_mention(item)
          Array(item["combined"]).select { |mention| Deduper.for_every_child?("year_groups" => listed_years(mention)) }
                                 .reduce { |first, second| merge_event_items(first, second) }
        end

        def years_mentioned(item)
          Array(FieldLookup.field(item, :listed_year_groups)).reject { |label| YearGroups.whole_school_label?(label) }
        end

        def partition_deterministic_events(items, notice_index, matched_out)
          candidates = active_candidate_index(notice_index).values
          Array(items).each_with_object([]) do |item, unmatched|
            match, _score = @fallback.deterministic_event_match(item, candidates)
            if match
              matched_out << merge_entry(:event, item, match, among: candidates)
            else
              unmatched << item
            end
          end
        end

        # The saved copy with this item's ID, or the one it was merged into.
        def same_id_target(item, kind, index)
          id = saved_id(item, kind, index)
          return unless id

          kept_id = resolve_exact_target(index[id], index)
          return { fingerprint: kept_id } unless index.key?(kept_id)

          kept_id == id ? index[id] : merged_away_target(index[kept_id], index[id])
        end

        # The AI adds "Whole School" to some events that name no years, and that
        # changes the ID they are saved under. Events used to be saved under every
        # label that their mentions gave.
        def saved_id(item, kind, index)
          ids = [compute_fingerprint(item, kind)]
          if kind == :event
            other_years = [FieldLookup.field(item, :listed_year_groups)].compact
            other_years << ["Whole School"] if FieldLookup.clean_list(FieldLookup.field(item, :year_groups)).empty?
            ids += other_years.map { |years| compute_fingerprint(item.merge("year_groups" => years), kind) }
          end
          ids.find { |id| index.key?(id) }
        end

        # Saved under the merged event's own ID, because the store knows which details
        # were chosen between the two. It is still known at its own time and place, and
        # was then another session than the kept event's.
        def merged_away_target(kept, merged)
          own = @fallback.places_differ?(merged, kept) ? merged.slice(:location, :year_groups) : {}
          own[:start_time] = merged[:start_time] if merged[:start_time]
          session = own <= kept ? kept : merged
          kept.merge(own, merged_id: merged[:fingerprint], kept: kept, matched_items: session[:matched_items])
        end

        # Remembers which items this newsletter matched to a saved event, so that
        # another session isn't merged on top of them.
        def merge_entry(kind, item, target, among: [])
          item = without_shared_years(with_named_years(item), target, among) if kind == :event
          (target[:matched_items] ||= []) << item
          saved = target[:kept] || target
          saved[:start_time] = FieldLookup.non_empty_str(item, :start_time) unless target[:start_time]
          entry = @fallback.result_entry(kind, item, target[:fingerprint], :merge)
          target[:merged_id] ? entry.merge(merged_id: target[:merged_id]) : entry
        end

        # A general mention clears the years that another one named. A saved event
        # for some of the years still needs them, or the others would miss it.
        def with_named_years(item)
          named = FieldLookup.field(item, :listed_year_groups)
          named && year_groups_of(item).empty? ? item.merge("year_groups" => named) : item
        end

        # A general mention fits every session of an event, so its year groups
        # don't say who goes to this one, unless this one is for all of them.
        def without_shared_years(item, target, among)
          return item if years_without_session(item, [target]).empty?

          sessions = among.select do |saved|
            next true if saved == target

            saved[:start_date] == target[:start_date] && !Deduper.conflicting?(item, saved) &&
              fits_as_well?(item, saved, target)
          end
          return item unless @fallback.several_sessions?(sessions.uniq { |saved| saved[:fingerprint] })

          item.merge("year_groups" => years_without_session(item, sessions))
        end

        # "Swimming Carnival" is as close to the senior carnival as to the junior one.
        def fits_as_well?(item, saved, target)
          return true if Deduper.canonical_key(saved) == Deduper.canonical_key(target)

          words, *names = [item, saved, target].map do |event|
            @fallback.normalize_title_tokens(FieldLookup.field(event, :title))
          end
          likeness = names.map { |name| @fallback.token_similarity(words, name) }
          @fallback.same_title?(words, names.first) && likeness.first >= likeness.last
        end

        # Years that no session names stay, or those families would miss the event.
        def years_without_session(item, sessions)
          named = sessions.map { |session| Deduper.named_years(session) }
          return [] if named.any?(&:empty?)

          YearGroups.years_covered(Deduper.years_in(item)).uniq.reject { |year| named.flatten.include?(year.downcase) }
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

        def canonical_targets(item, kind, canonical_index)
          return Array(canonical_index[Deduper.routine_canonical_key(item)]) if kind == :routine

          fitting = same_name_events(item, canonical_index).select { |cand| @fallback.same_session?(item, cand) }
          # The one in the same place goes first.
          fitting.partition { |cand| !@fallback.places_differ?(item, cand) }.flatten(1)
        end

        def same_name_events(item, canonical_index)
          Array(canonical_index[Deduper.canonical_key(item)])
            .flat_map { |saved| saved[:kept] ? merged_away_targets(saved) : [saved] }
        end

        # By title and date, events that were merged away last.
        def build_canonical_index(notice_index)
          active = DedupPolicy.approved_first_ordered(active_candidate_index(notice_index).values)
          (active + merged_away_events(notice_index)).each_with_object({}) do |cand, map|
            key = Deduper.canonical_key(cand)
            next if key[0].empty? || key[1].empty?

            (map[key] ||= []) << cand
          end
        end

        def merged_away_events(notice_index)
          notice_index.values.select { |cand| cand[:status] == "merged" }.filter_map do |merged|
            kept = notice_index[resolve_exact_target(merged, notice_index)]
            merged.merge(kept: kept) unless kept.nil? || %w[merged skipped].include?(kept[:status])
          end
        end

        # The kept event under the merged one's name. Made for each item, because an
        # earlier one may have given the kept event a time or a session.
        def merged_away_targets(merged)
          kept = merged[:kept]
          [kept.merge(merged_id: merged[:fingerprint], kept: kept), merged_away_target(kept, merged)]
            .map { |cand| cand.merge(merged.slice(:title, :start_date)) }
        end

        # A routine that this newsletter repeats for a new term is running again, so
        # it still explains a reminder in the same newsletter.
        def widen_dates!(saved, routine)
          start_date, end_date = %i[start_date end_date].map { |field| FieldLookup.non_empty_str(routine, field) }
          return unless start_date

          saved[:start_date] &&= [saved[:start_date], start_date].min
          saved[:end_date] &&= end_date && [saved[:end_date], end_date].max
        end

        def build_routine_canonical_index(routine_index)
          DedupPolicy.approved_first_ordered(active_routine_index(routine_index).values)
                     .each_with_object({}) do |cand, map|
                       key = Deduper.routine_canonical_key(cand)
                       kept = routine_index[resolve_exact_target(cand, routine_index)]
                       next if key[0].empty? || kept.nil? || kept[:status] == "skipped"

                       map[key] = Array(map[key]) | [kept]
                     end
        end
      end
    end
  end
end
