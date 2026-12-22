# frozen_string_literal: true

require "date"
require_relative "ingestion/pipeline_constants"
require_relative "routes/route_params"
require_relative "validation_constants"

module SchoolBell
  module AppHelpers
    include RouteParams

    SAMPLE_JSON_PATH = File.expand_path("../data/sample_extracted.json", __dir__)
    FINGERPRINT_REGEX = /\A[a-f0-9]{64}\z/

    def ingestion_deadline
      Process.clock_gettime(Process::CLOCK_MONOTONIC) + Ingestion::Pipeline::INGESTION_BUDGET_SECONDS
    end

    def build_sync_service_for(sub)
      refreshed = deps[:oauth].refresh_access_token(sub: sub)
      deps[:sync_service_factory].call(refreshed[:access_token])
    end
  end
end
