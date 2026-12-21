# frozen_string_literal: true

module SchoolBell
  module Ingestion
    class QuotaError < StandardError; end
    class QuotaExceededError < QuotaError; end
  end

  module QuotaErrors
    QuotaError = Ingestion::QuotaError
    QuotaExceededError = Ingestion::QuotaExceededError
  end
end
