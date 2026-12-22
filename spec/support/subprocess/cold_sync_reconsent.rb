# frozen_string_literal: true

# BL-021 cold first-touch: a calendar sync whose OAuth refresh raises
# InvalidGrantError (before the sync factory loads) must return the 401
# sync_reconsent redirect, proving the rescue constants resolve cold.
require_relative "cold_app_helper"
require_relative "../../../lib/auth/errors"

class ColdSyncRunner
  include ColdAppHelper

  def run
    factory_called = [false]
    factory = lambda do |_access_token|
      factory_called[0] = true
      raise "sync factory must not be called"
    end
    oauth = ColdOauthStub.new(refresh_error: SchoolBell::Auth::InvalidGrantError.new("revoked"))

    build_cold_deps(
      oauth: oauth, url_fetcher: ColdNoop.new, ingestion_pipeline: ColdNoop.new, sync_service_factory: factory
    )

    fingerprint = "a" * 64
    cold_repo.upsert_notice(
      fingerprint,
      { title: "Cold Sync Event", start_date: "2026-10-12", all_day: true,
        status: "pending", sync_status: "unsynced" }
    )

    sign_in!
    token = csrf_token_for("/events")
    post "/notices/#{fingerprint}/approve", {}, { "HTTP_X_CSRF_TOKEN" => token }

    puts "SYNC_STATUS=#{last_response.status}"
    puts "SYNC_LOCATION=#{last_response.headers["location"]}"
    puts "FACTORY_CALLED=#{factory_called[0]}"
    sync_loaded = $LOADED_FEATURES.any? do |feature|
      feature.end_with?("calendar/sync_service.rb") || feature.include?("google/apis/calendar_v3")
    end
    puts "SYNC_FILE_LOADED=#{sync_loaded}"
  end
end

ColdSyncRunner.new.run
