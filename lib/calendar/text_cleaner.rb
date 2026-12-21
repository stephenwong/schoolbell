# frozen_string_literal: true

module SchoolBell
  module Calendar
    module TextCleaner
      URL_PATTERN = %r{(?:https?|ftp):\S+|(?<!\w)//\S+|(?:javascript|vbscript|data|mailto):\s*\S+|\bwww\.\S+}i

      module_function

      def clean(text)
        text.to_s.gsub(URL_PATTERN, "").gsub(/\s+/, " ").strip
      end
    end
  end
end
