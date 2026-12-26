# frozen_string_literal: true

require_relative "field_lookup"

module SchoolBell
  # What to bring or wear for an event (BL-002). `prep_notes` is what the
  # newsletter or a parent says, and `prep_idea` is the AI's own suggestion,
  # which is never shown without AI_NOTE. Each method takes a saved event.
  module PrepDetails
    AI_NOTE = "AI-generated, not from the newsletter"

    module_function

    def notes(record)
      text(record, :prep_notes)
    end

    # The suggestion, unless what the newsletter or a parent says beats it.
    def idea(record)
      text(record, :prep_idea) unless notes(record)
    end

    def used_idea(record)
      idea(record) if FieldLookup.field(record, :prep_idea_used) == true
    end

    # The notes, or else an idea that a parent chose to use.
    def agreed(record)
      notes(record) || used_idea(record)
    end

    # The calendar entry's line. Nil for an idea nobody has used.
    def line(record)
      return "Bring / wear: #{notes(record)}" if notes(record)

      "Bring / wear (#{AI_NOTE}): #{used_idea(record)}" if used_idea(record)
    end

    # Whether the card has an Update Calendar button, which is the only way a
    # used suggestion reaches an added event.
    def calendar_update?(record)
      FieldLookup.field(record, :status) == "approved" && FieldLookup.field(record, :sync_status) != "detached"
    end

    # A parent's changes, ready to save. A box that still holds the used idea
    # wasn't changed, and any other change to it undoes "Use this".
    def parent_change(record, updates)
      return updates unless updates.key?(:prep_notes)
      return updates.except(:prep_notes) if used_idea(record) && updates[:prep_notes] == used_idea(record)

      updates.merge(prep_idea_used: false)
    end

    # The idea that a combined event keeps. A blank one is filled, and a used one
    # beats an unused one.
    def combined_idea(kept, other)
      return {} unless text(other, :prep_idea)

      used = FieldLookup.field(other, :prep_idea_used) == true
      return {} if text(kept, :prep_idea) && (FieldLookup.field(kept, :prep_idea_used) == true || !used)

      { prep_idea: text(other, :prep_idea), prep_idea_used: used }
    end

    def text(record, field)
      value = FieldLookup.field(record, field).to_s.strip
      value unless value.empty?
    end
  end
end
