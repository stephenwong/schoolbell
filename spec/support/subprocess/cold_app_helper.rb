# frozen_string_literal: true

# Shared harness for the BL-021 cold first-touch subprocess scripts. These run
# in a fresh `bundle exec ruby` process (not under RSpec) so module-level
# constants must resolve without the heavy ingestion/calendar files loaded.
require "rack/test"
require "stringio"
require_relative "../../../app"
require_relative "../fake_firestore"

class ColdNoop
  def method_missing(*)
    nil
  end

  def respond_to_missing?(*)
    true
  end
end

class ColdOauthStub
  CALENDAR_SCOPE = "https://www.googleapis.com/auth/calendar.events"

  def initialize(refresh_error: nil)
    @refresh_error = refresh_error
  end

  def authorization_url(**)
    { url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1", state: "s1",
      nonce: "n1", code_verifier: "cv1" }
  end

  def exchange_code(**)
    { sub: "sub-parent-1", email: "parent1@household.test", access_token: "ya29.test", expires_in: 3600,
      scope: "openid email profile #{CALENDAR_SCOPE}", refresh_token_present: true }
  end

  def oauth_token_record(**)
    nil
  end

  def refresh_token_present?(**)
    true
  end

  def refresh_access_token(**)
    raise @refresh_error if @refresh_error

    { access_token: "ya29.fresh", expires_in: 3600, scope: CALENDAR_SCOPE }
  end
end

module ColdAppHelper
  include Rack::Test::Methods

  attr_reader :cold_deps, :cold_repo

  def build_cold_deps(oauth:, url_fetcher:, ingestion_pipeline:, sync_service_factory:)
    cfg = SchoolBell::Config.new(ENV)
    @cold_repo = SchoolBell::Store::FirestoreRepo.new(
      client: FakeFirestore::Client.new({}), prefix: cfg.firestore_prefix
    )
    noop = ColdNoop.new
    @cold_deps = {
      config: cfg, logger: SchoolBell::Security::LogRedactor.new(io: StringIO.new),
      repo: @cold_repo,
      token_cipher: SchoolBell::Auth::TokenCipher.new(key: cfg.token_encryption_key, key_version: 1),
      oauth: oauth, url_fetcher: url_fetcher, html_extractor: noop, extraction_client: noop,
      decisions_client: noop, duplicate_matcher: noop, notice_deduplicator: noop, sanitizer: noop,
      ingestion_pipeline: ingestion_pipeline, sync_service_factory: sync_service_factory
    }
    SchoolBell::Container.validate_deps!(@cold_deps)
    @rack_app = SchoolBell::App.rack_app(@cold_deps)
  end

  def app
    @rack_app
  end

  def sign_in!
    get "/auth/login"
    get "/auth/callback", code: "auth-code", state: "s1"
    raise "cold sign-in failed with status #{last_response.status}" unless last_response.status == 302
  end

  def csrf_token_for(path)
    get path
    last_response.body[/<meta name="csrf-token" content="([^"]+)"/, 1]
  end
end
