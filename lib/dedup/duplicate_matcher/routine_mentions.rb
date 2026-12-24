# frozen_string_literal: true

require_relative "../deduper"
require_relative "../../field_lookup"
require_relative "../../validation_constants"

module SchoolBell
  module Dedup
    class DuplicateMatcher
      # Several routines in one newsletter can match the same saved routine, such
      # as Library on Monday for Year 3 and on Tuesday for Year 4.
      module DuplicateMatcherRoutineMentions
        private

        def settle_routines(entries, routine_index)
          entries.group_by { |entry| entry[:fingerprint] }.flat_map do |fingerprint, group|
            saved = routine_index[fingerprint]
            saved ? settle_mentions(group, saved) : group
          end
        end

        def settle_mentions(entries, saved)
          updates = updates_to(saved, entries.map { |entry| entry[:routine] })
          entries.map do |entry|
            item = entry[:routine]
            if updates.key?(item)
              entry.merge(routine: updates[item])
            elsif (updates.empty? ? [saved] : updates.values).any? { |routine| reminder_of?(item, routine) }
              entry.merge(routine: item.merge("days_of_week" => []))
            else
              @fallback.result_entry(:routine, item, own_id(item, saved), :new)
            end
          end
        end

        # A routine keeps the ID of its first mention, even after a newsletter changes
        # its years or days. When that mention comes back, it needs another ID.
        def own_id(item, saved)
          id = compute_fingerprint(item, :routine)
          id == saved[:fingerprint] ? Digest::SHA256.hexdigest("#{id}:again") : id
        end

        # The mentions that may change the saved routine, each with every day that
        # the newsletter lists for the same years.
        def updates_to(saved, items)
          updates = claims_on(saved, items)
          updates = updates.reject { |item| updates.any? { |other| reminder_of?(item, other) } }
          updates.to_h do |item|
            listed = updates.select { |other| named_years(other) == named_years(item) }.flat_map { |other| days(other) }
            [item, listed.uniq.size > days(item).size ? item.merge("days_of_week" => in_order(listed)) : item]
          end
        end

        # The saved routine goes to the mentions for its own years first.
        def claims_on(saved, items)
          others = items.reject { |item| reminder_of?(item, saved) }
          same_years = others.select { |item| named_years(item) == named_years(saved) }
          (same_years | others).each_with_object([]) do |item, claims|
            claims << item unless another_routine?(item, saved, claims)
          end
        end

        # The same name for other years on other days is another routine, because
        # saving it over this one would lose the days of the years it leaves out.
        # A mention for every child may change the saved days, but not those of
        # another mention. The mention that a parent corrected still belongs to its routine.
        def another_routine?(item, saved, claims)
          return false if saved[:edited] && compute_fingerprint(item, :routine) == saved[:fingerprint]

          (named_years(item).empty? ? claims : [saved, *claims]).any? do |other|
            named_years(item) != named_years(other) && days(item) != days(other) && !reminder_of?(other, item)
          end
        end

        # A mention for some of the years on some of the days changes neither.
        def reminder_of?(item, routine)
          years, all_years = [item, routine].map { |other| named_years(other) }
          years.any? && years != all_years && (all_years.empty? || (years - all_years).empty?) &&
            (days(item) - days(routine)).empty?
        end

        def named_years(routine)
          Deduper.named_years(routine)
        end

        def days(routine)
          @fallback.normalize_days(FieldLookup.field(routine, :days_of_week)).sort
        end

        def in_order(days)
          ValidationConstants::WEEKDAYS & days
        end
      end
    end
  end
end
