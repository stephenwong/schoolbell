# frozen_string_literal: true

require_relative "../errors/quota_errors"
require_relative "../extraction/errors"
require_relative "errors"

# BL-021 Phase 1 constant decoupling: the budget and persist-failure list
# live on Pipeline but in this lightweight file, so route handlers and app
# helpers can reference them at load/call time without requiring the heavy
# pipeline (and its AI client/Faraday stack). Pipeline requires this file
# instead of defining the constants itself, preserving object identity.
module SchoolBell
  module Ingestion
    class Pipeline
      INGESTION_BUDGET_SECONDS = 50
      PERSIST_FAILURE_ERRORS = [
        QuotaErrors::QuotaError, Extraction::ExtractionError, Extraction::SanitizationError
      ].freeze
    end
  end
end
