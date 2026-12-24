# frozen_string_literal: true

require_relative "../text_scrub"

module SchoolBell
  module Calendar
    module TextCleaner
      module_function

      def clean(text)
        TextScrub.strip_links(text.to_s).gsub(/\s+/, " ").strip
      end
    end
  end
end
