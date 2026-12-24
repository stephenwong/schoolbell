# frozen_string_literal: true

require "stringio"
require_relative "fake_firestore"
require_relative "../../app"
# BL-021 Phase 1: app boot no longer loads the heavy service classes, so the
# test doubles here require their files explicitly.
require_relative "../../lib/auth/google_oauth"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../../lib/dedup/notice_deduplicator"
require_relative "../../lib/calendar/sync_service"
require_relative "../../lib/extraction/open_router_decisions_client"
require_relative "../../lib/extraction/open_router_client"
require_relative "../../lib/extraction/sanitizer"
require_relative "../../lib/ingestion/html_extractor"
require_relative "../../lib/ingestion/pipeline"
require_relative "../../lib/ingestion/url_fetcher"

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
    duplicate_matcher = SchoolBell::Dedup::DuplicateMatcher.new(decisions_client: nil, logger: logger)

    html_extractor = SchoolBell::Ingestion::HtmlExtractor.new
    sanitizer = SchoolBell::Extraction::Sanitizer.new
    pipeline = SchoolBell::Ingestion::Pipeline.new(
      html_extractor: html_extractor, url_fetcher: mocks[:url_fetcher],
      extraction_client: mocks[:extraction_client], sanitizer: sanitizer,
      repo: repo, model_name: cfg.extraction_model,
      duplicate_matcher: duplicate_matcher, logger: logger
    )

    notice_deduplicator = SchoolBell::Dedup::NoticeDeduplicator.new(
      repo: repo, decisions_client: mocks[:decisions_client], logger: logger
    )
    deps = {
      config: cfg, logger: logger, repo: repo, token_cipher: cipher,
      oauth: mocks[:oauth], url_fetcher: mocks[:url_fetcher],
      html_extractor: html_extractor, extraction_client: mocks[:extraction_client],
      decisions_client: mocks[:decisions_client], duplicate_matcher: duplicate_matcher,
      notice_deduplicator: notice_deduplicator, sanitizer: sanitizer,
      ingestion_pipeline: pipeline, sync_service_factory: ->(token) { calendar_for(token, mocks) }
    }
    SchoolBell::Container.validate_deps!(deps)
    [deps, mocks.merge(store: mem_store)]
  end

  # Refuses any token but the refreshed one, as Google would.
  def calendar_for(token, mocks)
    refreshed = mocks[:oauth].refresh_access_token(sub: "sub-parent-1")[:access_token]
    raise ArgumentError, "calendar asked for with #{token.inspect}, not the refreshed token" if token != refreshed

    mocks[:sync_service]
  end

  def build_service_mocks
    {
      oauth: instance_double(SchoolBell::Auth::GoogleOAuth),
      url_fetcher: instance_double(SchoolBell::Ingestion::UrlFetcher),
      extraction_client: instance_double(SchoolBell::Extraction::OpenRouterClient),
      decisions_client: instance_double(SchoolBell::Extraction::OpenRouterDecisionsClient),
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

  ROUTINE_DEFAULTS = {
    title: "Library Day", year_groups: ["Year 2"], days_of_week: ["TU"],
    effective_label: "Term 2", start_date: "2026-04-20", end_date: "2026-06-26",
    reminder_time: "07:00", status: "pending", sync_status: "unsynced"
  }.freeze

  def seed_routine(fingerprint = "a" * 64, **overrides)
    deps[:repo].upsert_routine(fingerprint, ROUTINE_DEFAULTS.merge(overrides))
  end

  # A scanned issue. Not seed_newsletter, which the pipeline specs already use.
  def seed_issue(sha = "d" * 64, heading: "Newsletter 12th October, Term 4 Week 1", date: "2026-10-12", **fields)
    defaults = { status: "ok", newsletter_heading: heading, newsletter_heading_date: date, newsletter_date: date }
    deps[:repo].save_newsletter(sha, defaults.merge(fields))
  end

  def stub_refresh_access_token(oauth, access_token: "ya29.fresh", sub: "sub-parent-1")
    allow(oauth).to receive(:refresh_access_token).with(sub: sub)
                                                  .and_return(access_token: access_token)
  end

  def expect_url_fetch(url, data:, final_url: url, times: 1)
    expect(mocks[:url_fetcher]).to receive(:fetch_with_final_url)
      .exactly(times).times
      .with(url, deadline: kind_of(Numeric))
      .and_return(data: data, final_url: final_url)
  end

  def expect_url_fetch_error(url, error_class, message, times: 1)
    expect(mocks[:url_fetcher]).to receive(:fetch_with_final_url)
      .exactly(times).times
      .with(url, deadline: kind_of(Numeric))
      .and_raise(error_class, message)
  end

  def post_with_csrf(path, params = {}, csrf:, htmx: false)
    headers = { "HTTP_X_CSRF_TOKEN" => csrf }
    headers["HTTP_HX_REQUEST"] = "true" if htmx
    post path, params, headers
  end

  def stub_oauth_authorization_url(oauth, reconsent: nil, expect_call: false)
    receiver = expect_call ? expect(oauth) : allow(oauth)
    stub = receiver.to receive(:authorization_url)
    stub = stub.with(reconsent: reconsent) unless reconsent.nil?
    stub.and_return(
      url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1",
      state: "s1", nonce: "n1", code_verifier: "cv1"
    )
  end

  # rubocop:disable-next Metrics/ParameterLists
  def stub_oauth_callback(oauth, sub:, email:, refresh_token_present:, access_token:,
                          expect_call: false, reconsent: nil)
    stub_oauth_authorization_url(oauth, reconsent: reconsent, expect_call: expect_call)
    receiver = expect_call ? expect(oauth) : allow(oauth)
    receiver.to receive(:exchange_code).and_return(
      sub: sub, email: email, access_token: access_token,
      expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
      refresh_token_present: refresh_token_present
    )
  end

  def sign_in_via_callback(oauth, sub: "sub-parent-1", refresh_token_present: true,
                           email: "parent1@household.test", access_token: "ya29.test")
    stub_oauth_callback(
      oauth, sub: sub, email: email, access_token: access_token,
             refresh_token_present: refresh_token_present
    )

    get "/auth/login"
    get "/auth/callback", code: "auth-code", state: "s1"
  end

  def seed_oauth_token(sub: "sub-parent-1", encrypted: nil)
    encrypted ||= deps[:token_cipher].encrypt("rt-secret", sub: sub)
    deps[:repo].upsert_oauth_token(
      sub: sub, email: "parent1@household.test", encrypted_refresh_token: encrypted
    )
  end

  def revoke_sessions_from_other_instance(sub)
    other_store = SchoolBell::Store::SessionRevocationStore.new(
      client: FakeFirestore::Client.new(mocks[:store]), prefix: deps[:config].firestore_prefix
    )
    other_store.bump!(sub)
  end

  def signed_in_csrf_and_cookie(path:)
    sign_in_via_callback(mocks[:oauth])
    cookie = last_response.headers["set-cookie"].split(";").first
    { csrf: csrf_token_for(path), cookie: cookie }
  end
end # rubocop:enable Metrics/ModuleLength

RSpec.shared_context "rack app with fake deps" do
  include Rack::Test::Methods
  include FakeDepsHelper

  let(:built) { build_test_deps }
  let(:deps) { built[0] }
  let(:mocks) { built[1] }
  let(:app) { SchoolBell::App.rack_app(deps) }
  let(:csrf_path) { "/events" }
  let(:csrf) { csrf_token_for(csrf_path) }

  before do
    allow(mocks[:oauth]).to receive(:oauth_token_record).and_return(nil)
  end
end
