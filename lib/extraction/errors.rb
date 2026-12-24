# frozen_string_literal: true

module SchoolBell
  module Extraction
    class ExtractionError < StandardError; end
    class SanitizationError < StandardError; end
    class DecisionError < StandardError; end
  end
end
