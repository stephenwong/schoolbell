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

      def secure_match_any?(actual, candidates)
        matched = false
        Array(candidates).each do |candidate|
          matched = true if secure_match?(actual, candidate)
        end
        matched
      end
    end
  end
end
