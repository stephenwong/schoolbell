# frozen_string_literal: true

require_relative "../hidden_words"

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

    def newsletters_by_sha_map
      @newsletters_by_sha_map ||= Array(deps[:repo].list_newsletters).to_h { |nl| [nl[:sha256].to_s, nl] }
    end
  end
end
