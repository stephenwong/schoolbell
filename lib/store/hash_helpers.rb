# frozen_string_literal: true

module SchoolBell
  module Store
    module HashHelpers
      module_function

      def blank_value?(val)
        val.nil? || (val.is_a?(String) && val.strip.empty?)
      end

      def symbolize_keys(hash)
        hash.transform_keys(&:to_sym)
      end
    end
  end
end
