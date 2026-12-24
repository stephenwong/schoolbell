# frozen_string_literal: true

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

    def newsletters_by_sha_map
      @newsletters_by_sha_map ||= Array(deps[:repo].list_newsletters).to_h { |nl| [nl[:sha256].to_s, nl] }
    end
  end
end
