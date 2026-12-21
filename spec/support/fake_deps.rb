# frozen_string_literal: true

require "stringio"
require_relative "fake_firestore"
require_relative "../../app"

module FakeDepsHelper
  def build_test_deps
    mem_store = {}
    cfg = SchoolBell::Config.new(ENV)
    repo = SchoolBell::Store::FirestoreRepo.new(
      client: FakeFirestore::Client.new(mem_store), prefix: cfg.firestore_prefix
    )
    cipher = SchoolBell::Auth::TokenCipher.new(key: cfg.token_encryption_key, key_version: 1)
    logger = SchoolBell::Security::LogRedactor.new(io: StringIO.new)
    mocks = build_service_mocks
    duplicate_matcher = SchoolBell::Calendar::DuplicateMatcher.new(decisions_client: nil, logger: logger)

    html_extractor = SchoolBell::Ingestion::HtmlExtractor.new
    sanitizer = SchoolBell::Extraction::Sanitizer.new
    pipeline = SchoolBell::Ingestion::Pipeline.new(
      html_extractor: html_extractor, url_fetcher: mocks[:url_fetcher],
      gemini_client: mocks[:gemini_client], sanitizer: sanitizer,
      repo: repo, model_name: cfg.gemini_model,
      duplicate_matcher: duplicate_matcher, logger: logger
    )

    notice_deduplicator = SchoolBell::Calendar::NoticeDeduplicator.new(
      repo: repo, decisions_client: mocks[:decisions_client], logger: logger
    )
    deps = {
      config: cfg, logger: logger, repo: repo, token_cipher: cipher,
      oauth: mocks[:oauth], url_fetcher: mocks[:url_fetcher],
      html_extractor: html_extractor, gemini_client: mocks[:gemini_client],
      decisions_client: mocks[:decisions_client], duplicate_matcher: duplicate_matcher,
      notice_deduplicator: notice_deduplicator, sanitizer: sanitizer,
      ingestion_pipeline: pipeline, sync_service_factory: ->(_token) { mocks[:sync_service] }
    }
    SchoolBell::Container.validate_deps!(deps)
    [deps, mocks.merge(store: mem_store)]
  end

  def build_service_mocks
    {
      oauth: instance_double(SchoolBell::Auth::GoogleOAuth),
      url_fetcher: instance_double(SchoolBell::Ingestion::UrlFetcher),
      gemini_client: instance_double(SchoolBell::Extraction::GeminiClient),
      decisions_client: instance_double(SchoolBell::Extraction::DecisionsClient),
      sync_service: instance_double(SchoolBell::Calendar::SyncService)
    }
  end

  def extract_csrf_token(html)
    match = html.match(/<meta name="csrf-token" content="([^"]+)"/)
    match ? match[1] : nil
  end

  def csrf_token_for(path)
    get path
    token = extract_csrf_token(last_response.body)
    return token if last_response.status == 200 && token

    snippet = last_response.body.to_s[0, 200].inspect
    raise "Could not obtain CSRF token for GET #{path}: status=#{last_response.status} body=#{snippet}"
  end

  def seed_notice(fingerprint = "a" * 64, **overrides)
    defaults = {
      title: "P&C Meeting", start_date: "2026-06-10", all_day: true,
      status: "pending", sync_status: "unsynced"
    }
    deps[:repo].upsert_notice(fingerprint, defaults.merge(overrides))
  end

  def stub_refresh_access_token(oauth, access_token: "ya29.fresh", sub: "sub-parent-1")
    allow(oauth).to receive(:refresh_access_token).with(sub: sub)
                                                  .and_return(access_token: access_token)
  end

  def post_with_csrf(path, params = {}, csrf:, htmx: false)
    headers = { "HTTP_X_CSRF_TOKEN" => csrf }
    headers["HTTP_HX_REQUEST"] = "true" if htmx
    post path, params, headers
  end

  def sign_in_via_callback(oauth, sub: "sub-parent-1", refresh_token_present: true)
    allow(oauth).to receive(:authorization_url).and_return(
      url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1",
      state: "s1", nonce: "n1", code_verifier: "cv1"
    )
    allow(oauth).to receive(:exchange_code).and_return(
      sub: sub, email: "parent1@household.test", access_token: "ya29.test",
      expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
      refresh_token_present: refresh_token_present
    )

    get "/auth/login"
    get "/auth/callback", code: "auth-code", state: "s1"
  end
end

RSpec.shared_context "rack app with fake deps" do
  include Rack::Test::Methods
  include FakeDepsHelper

  let(:built) { build_test_deps }
  let(:deps) { built[0] }
  let(:mocks) { built[1] }
  let(:app) { SchoolBell::App.rack_app(deps) }
end
