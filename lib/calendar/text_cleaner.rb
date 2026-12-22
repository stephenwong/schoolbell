# frozen_string_literal: true

require_relative "../validation_constants"

module SchoolBell
  module Calendar
    module TextCleaner
      URL_PATTERN = ValidationConstants::URL_PATTERN

      module_function

      def clean(text)
        text.to_s.gsub(URL_PATTERN, "").gsub(/\s+/, " ").strip
      end
    end
  end
end
