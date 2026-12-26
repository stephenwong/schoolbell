# frozen_string_literal: true

module SchoolBell
  module Evals
    # What to bring or wear (BL-002). A key item's `bring` lists the words that a
    # stated note must include. An idea is the model's own, so it is only listed.
    module NoteScoring
      private

      def score_notes(events)
        noted = events.select(&:notes)
        {
          unstated_notes: noted.select { |event| nothing_stated?(event) }.map { |event| "#{event}: #{event.notes}" },
          missed_notes: lines_for(@items.select { |item| note_missed?(item) }),
          notes: noted.map { |event| "#{event}: #{event.notes} (#{stated_for(event)})" },
          ideas: events.select(&:idea).map { |event| "#{event}: #{event.idea}" }
        }
      end

      # The key items that an event stands for: the one it is paired with, the one
      # it repeats, and any that its title names too.
      def items_for(event)
        [@pairs.key(event), *@repeats.select { |_item, repeats| repeats.include?(event) }.keys,
         *@items.select { |item| item.named_in?(event) }].compact.uniq
      end

      def nothing_stated?(event)
        items = items_for(event)
        items.any? && items.none?(&:bring)
      end

      def stated_for(event)
        items = items_for(event)
        return "not in the key" if items.empty?

        stated = items.filter_map(&:bring)
        return "key: nothing stated" if stated.empty?

        "key: #{stated.flatten.empty? ? "any note" : stated.flatten.join(", ")}"
      end

      # An item that may be left out only counts when the model did list it.
      def note_missed?(item)
        return false unless item.bring && (item.must? || (item.kind == "either" && @pairs.key?(item)))

        found = [@pairs[item], *@repeats.fetch(item, []), *@pairs.values.select { |event| item.named_in?(event) }]
        found.compact.none? do |event|
          event.notes && item.bring.all? { |word| event.notes.downcase.include?(word.downcase) }
        end
      end
    end
  end
end
