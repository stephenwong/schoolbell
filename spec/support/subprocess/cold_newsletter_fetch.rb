# frozen_string_literal: true

# BL-021 cold first-touch: a newsletter fetch whose pipeline raises a
# PERSIST_FAILURE_ERRORS member must render the specific 422 message, proving
# INGESTION_ERRORS / INGESTION_BUDGET_SECONDS resolve without the pipeline file.
require_relative "cold_app_helper"
require_relative "../../../lib/errors/quota_errors"

class ColdUrlFetcher
  def fetch_with_final_url(url, deadline:) # rubocop:disable Lint/UnusedMethodArgument
    { data: "<html><body>newsletter</body></html>", final_url: url }
  end
end

class ColdPipeline
  def ingest(*, **)
    raise SchoolBell::Ingestion::QuotaError, "quota exhausted cold"
  end
end

class ColdNewsletterFetchRunner
  include ColdAppHelper

  def run
    build_cold_deps(
      oauth: ColdOauthStub.new,
      url_fetcher: ColdUrlFetcher.new,
      ingestion_pipeline: ColdPipeline.new,
      sync_service_factory: ->(_token) { raise "sync factory must not be called" }
    )

    sign_in!
    token = csrf_token_for("/events")
    post "/newsletters/fetch", { "url" => "https://school.example.edu.au/news" },
         { "HTTP_X_CSRF_TOKEN" => token }

    puts "FETCH_STATUS=#{last_response.status}"
    # The specific INGESTION_ERRORS rescue renders the pipeline's message; the
    # generic StandardError rescue would render "Something went wrong..."
    # instead (the apostrophe in the prefix is HTML-escaped by ERB, so match
    # on the message body plus absence of the generic text).
    specific_error = last_response.body.include?("quota exhausted cold") &&
                     !last_response.body.include?("Something went wrong while scanning")
    puts "FETCH_ERROR_PREFIX=#{specific_error}"
    pipeline_loaded = $LOADED_FEATURES.any? { |feature| feature.end_with?("ingestion/pipeline.rb") }
    puts "PIPELINE_FILE_LOADED=#{pipeline_loaded}"
  end
end

ColdNewsletterFetchRunner.new.run
