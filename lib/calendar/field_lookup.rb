# frozen_string_literal: true

module SchoolBell
  module Calendar
    module FieldLookup
      module_function

      def field(data, key)
        return nil unless data

        # Prefer an exact symbol/string key; fall through to the string key only when absent.
        data.fetch(key) { data[key.to_s] }
      end

      def non_empty_str(data, key)
        val = field(data, key).to_s.strip
        val.empty? ? nil : val
      end

      def clean_list(value)
        Array(value).map { |item| item.to_s.strip }.reject(&:empty?)
      end
    end
  end
end
