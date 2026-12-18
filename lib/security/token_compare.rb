# frozen_string_literal: true

require "rack/utils"

module SchoolBell
  module Security
    module TokenCompare
      module_function

      def secure_match?(actual, expected)
        a = actual.to_s
        b = expected.to_s
        !a.empty? && !b.empty? && Rack::Utils.secure_compare(a, b)
      end
    end
  end
end
