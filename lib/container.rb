# frozen_string_literal: true

require "json"
require "securerandom"
require "google/apis/calendar_v3"
require_relative "config"
require_relative "security/body_size_limiter"
require_relative "security/headers"
require_relative "security/log_redactor"
require_relative "security/rate_limiter"
require_relative "security/token_compare"
require_relative "auth/token_cipher"
require_relative "auth/allowlist_gate"
require_relative "auth/google_oauth"
require_relative "store/firestore_repo"
require_relative "ingestion/url_fetcher"
require_relative "ingestion/html_extractor"
require_relative "ingestion/quota_breaker"
require_relative "ingestion/pipeline"
require_relative "extraction/decisions_client"
require_relative "extraction/gemini_client"
require_relative "extraction/sanitizer"
require_relative "calendar/deduper"
require_relative "calendar/duplicate_matcher"
require_relative "calendar/notice_deduplicator"
require_relative "calendar/sync_service"

module SchoolBell
  module Container
    DEP_KEYS = %i[
      config logger repo token_cipher oauth url_fetcher html_extractor gemini_client
      decisions_client duplicate_matcher notice_deduplicator sanitizer ingestion_pipeline
      sync_service_factory
    ].freeze

    class DepsInjector
      def initialize(app, deps)
        @app = app
        @deps = deps
        Container.validate_deps!(@deps)
      end

      def call(env)
        env["schoolbell.deps"] = @deps
        @app.call(env)
      end
    end

    def self.default_deps(cfg)
      if @default_deps && @default_deps_config && !@default_deps_config.equal?(cfg)
        raise ArgumentError, "default deps already built for a different config"
      end

      @default_deps_config = cfg if @default_deps.nil? || @default_deps_config.nil?
      @default_deps ||= build_default_deps(cfg)
    end

    def self.build_default_deps(cfg)
      firestore = Google::Cloud::Firestore.new(project_id: cfg.firestore_project_id)
      repo = Store::FirestoreRepo.new(client: firestore, prefix: cfg.firestore_prefix)
      cipher = Auth::TokenCipher.new(key: cfg.token_encryption_key, key_version: 1)
      oauth = build_oauth(cfg, cipher, repo)
      logger = Security::LogRedactor.new
      stack = build_gemini_stack(cfg, repo, logger)
      url_fetcher = build_url_fetcher(cfg, logger)
      html_extractor = Ingestion::HtmlExtractor.new
      sanitizer = Extraction::Sanitizer.new
      pipeline = Ingestion::Pipeline.new(
        html_extractor: html_extractor, url_fetcher: url_fetcher, gemini_client: stack[:gemini_client],
        sanitizer: sanitizer, repo: repo, model_name: cfg.gemini_model,
        duplicate_matcher: stack[:duplicate_matcher], logger: logger
      )

      deps = {
        config: cfg, logger: logger, repo: repo, token_cipher: cipher, oauth: oauth,
        url_fetcher: url_fetcher, html_extractor: html_extractor, gemini_client: stack[:gemini_client],
        decisions_client: stack[:decisions_client], duplicate_matcher: stack[:duplicate_matcher],
        notice_deduplicator: stack[:notice_deduplicator],
        sanitizer: sanitizer, ingestion_pipeline: pipeline, sync_service_factory: build_sync_factory(cfg)
      }
      validate_deps!(deps)
    end

    def self.validate_deps!(deps)
      raise ArgumentError, "Invalid dependency keys (expected a Hash, got #{deps.class})" unless deps.is_a?(Hash)

      keys = deps.keys
      missing = DEP_KEYS - keys
      unexpected = keys - DEP_KEYS
      nil_values = DEP_KEYS.select { |key| deps.key?(key) && deps[key].nil? }
      return deps if missing.empty? && unexpected.empty? && nil_values.empty?

      problems = []
      problems << "missing: #{missing.join(", ")}" unless missing.empty?
      problems << "unexpected: #{unexpected.join(", ")}" unless unexpected.empty?
      problems << "nil values: #{nil_values.join(", ")}" unless nil_values.empty?
      raise ArgumentError, "Invalid dependency keys (#{problems.join("; ")})"
    end

    def self.build_url_fetcher(cfg, logger)
      Ingestion::UrlFetcher.new(allowed_hosts: cfg.allowed_newsletter_hosts, logger: logger)
    end

    def self.build_oauth(cfg, cipher, repo)
      gate = Auth::AllowlistGate.new(cfg.allowed_emails)
      Auth::GoogleOAuth.new(
        client_id: cfg.google_client_id, client_secret: cfg.google_client_secret,
        redirect_uri: cfg.oauth_redirect_uri, allowlist_gate: gate, token_cipher: cipher, repo: repo
      )
    end

    def self.build_gemini_stack(cfg, repo, logger)
      quota = Ingestion::QuotaBreaker.new(
        usage_counter_store: repo.usage_counters, max_daily_calls: cfg.max_daily_gemini_calls,
        timezone: cfg.calendar_timezone
      )
      gemini = Extraction::GeminiClient.new(api_key: cfg.gemini_api_key, model: cfg.gemini_model, quota_breaker: quota)
      decisions = Extraction::DecisionsClient.new(
        api_key: cfg.gemini_api_key, model: cfg.gemini_decision_model, quota_breaker: quota
      )
      {
        gemini_client: gemini, decisions_client: decisions,
        duplicate_matcher: Calendar::DuplicateMatcher.new(decisions_client: decisions, logger: logger),
        notice_deduplicator: Calendar::NoticeDeduplicator.new(
          repo: repo, decisions_client: decisions, logger: logger
        )
      }
    end

    def self.build_sync_factory(cfg)
      lambda do |access_token|
        service = Google::Apis::CalendarV3::CalendarService.new
        service.authorization = access_token
        Calendar::SyncService.new(
          calendar_id: cfg.default_calendar_id, calendar_timezone: cfg.calendar_timezone, service: service
        )
      end
    end
  end
end
