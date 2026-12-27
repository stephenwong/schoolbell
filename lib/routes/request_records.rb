# frozen_string_literal: true

require_relative "../hidden_words"
require_relative "../no_school"

module SchoolBell
  # Records several parts of one page need, read from Firestore once per
  # request. A Roda app instance serves a single request, so nothing here
  # outlives it.
  module RequestRecords
    private

    def family_settings
      @family_settings ||= deps[:repo].family_settings
    end

    # Call before changing anything. The updated card needs the settings too, and
    # a failed read at that point would hide a change that was saved.
    def load_family_settings!
      family_settings
    end

    # BL-043: what the family's hidden words leave on the page, and what they
    # take off it with the word that did. The lists aren't kept, because a page
    # can read them again after changing them.
    def split_by_words(records)
      HiddenWords.split(records, hidden_words: family_settings.hidden_words, keep_words: family_settings.keep_words)
    end

    def visible_notices(notices = deps[:repo].list_notices) = split_by_words(notices).first

    def visible_routines(routines = deps[:repo].list_routines) = split_by_words(routines).first

    # BL-037: reads every event, even one that the family's words hide, because
    # marking it No school was a parent's decision.
    # Kept for the request, so in one that changes an event, call it only afterwards.
    def no_school_rule(notices = nil)
      @no_school_rule ||= NoSchool.new(events: notices || deps[:repo].list_notices,
                                       dates: family_settings.no_school_dates, children: saved_children)
    end

    # Every event and routine as they are once a change is saved, for what goes
    # back beside the card.
    def lists_after_saving
      @lists_after_saving ||= { notices: deps[:repo].list_notices, routines: deps[:repo].list_routines }
    end

    def saved_children
      family_settings.children || []
    end

    def newsletters_by_sha_map
      @newsletters_by_sha_map ||= Array(deps[:repo].list_newsletters).to_h { |nl| [nl[:sha256].to_s, nl] }
    end
  end
end
