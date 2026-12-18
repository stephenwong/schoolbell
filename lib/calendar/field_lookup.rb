# frozen_string_literal: true

module SchoolBell
  module Calendar
    module FieldLookup
      module_function

      def field(data, key)
        data.fetch(key) { data[key.to_s] }
      end

      def non_empty_str(data, key)
        val = field(data, key)&.to_s&.strip
        val.nil? || val.empty? ? nil : val
      end
    end
  end
end
