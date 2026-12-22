# frozen_string_literal: true

require "json"
require "securerandom"
require_relative "config"
require_relative "lazy_deps"
require_relative "security/body_size_limiter"
require_relative "security/headers"
require_relative "security/lazy_store"
require_relative "security/log_redactor"
require_relative "security/rate_limiter"
require_relative "security/token_compare"
require_relative "auth/token_cipher"
require_relative "auth/allowlist_gate"
require_relative "store/firestore_repo"

# BL-021 Phase 1: boot must not load the heavy SDKs (google-cloud-firestore,
# google-apis-calendar_v3, faraday, jwt) that anonymous pages never use.
# Only lightweight files are required above; every heavy dep is built lazily
# on first access by LazyDeps (requiring its gem/file inside the builder),
# behind Monitor-synchronized memoization.
module SchoolBell
  module Container # rubocop:disable Metrics/ModuleLength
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
      quota_breaker = build_quota_breaker(cfg)
      validate_deps!(LazyDeps.new(builders(cfg, quota_breaker)))
    end

    # Shared QuotaBreaker for the Gemini/Decisions stack, built on first use
    # of either client (memoized in the returned lambda's closure).
    def self.build_quota_breaker(cfg)
      holder = {}
      lambda do |deps|
        holder[:quota_breaker] ||= begin
          require_relative "ingestion/quota_breaker"
          Ingestion::QuotaBreaker.new(
            usage_counter_store: deps[:repo].usage_counters, max_daily_calls: cfg.max_daily_gemini_calls,
            timezone: cfg.calendar_timezone
          )
        end
      end
    end

    def self.builders(cfg, quota_breaker)
      core_builders(cfg).merge(ai_builders(cfg, quota_breaker))
    end

    def self.core_builders(cfg)
      {
        config: ->(_deps) { cfg },
        logger: ->(_deps) { Security::LogRedactor.new },
        repo: lambda { |deps|
          Store::FirestoreRepo.new(
            client: nil, project_id: cfg.firestore_project_id, prefix: cfg.firestore_prefix, logger: deps[:logger]
          )
        },
        token_cipher: ->(_deps) { Auth::TokenCipher.new(key: cfg.token_encryption_key, key_version: 1) },
        oauth: ->(deps) { build_oauth(cfg, deps) },
        url_fetcher: ->(deps) { build_url_fetcher(cfg, deps[:logger]) },
        html_extractor: ->(_deps) { build_html_extractor },
        sanitizer: ->(_deps) { build_sanitizer },
        sync_service_factory: ->(_deps) { build_sync_factory(cfg) }
      }
    end

    def self.ai_builders(cfg, quota_breaker)
      {
        gemini_client: ->(deps) { build_gemini_client(cfg, deps, quota_breaker) },
        decisions_client: ->(deps) { build_decisions_client(cfg, deps, quota_breaker) },
        duplicate_matcher: ->(deps) { build_duplicate_matcher(deps) },
        notice_deduplicator: ->(deps) { build_notice_deduplicator(deps) },
        ingestion_pipeline: ->(deps) { build_ingestion_pipeline(cfg, deps) }
      }
    end

    def self.build_oauth(cfg, deps)
      require_relative "auth/google_oauth"
      gate = Auth::AllowlistGate.new(cfg.allowed_emails)
      Auth::GoogleOAuth.new(
        client_id: cfg.google_client_id, client_secret: cfg.google_client_secret,
        redirect_uri: cfg.oauth_redirect_uri, allowlist_gate: gate,
        token_cipher: deps[:token_cipher], repo: deps[:repo]
      )
    end

    def self.build_gemini_client(cfg, deps, quota_breaker)
      require_relative "extraction/gemini_client"
      Extraction::GeminiClient.new(
        api_key: cfg.gemini_api_key, model: cfg.gemini_model, quota_breaker: quota_breaker.call(deps)
      )
    end

    def self.build_decisions_client(cfg, deps, quota_breaker)
      require_relative "extraction/decisions_client"
      Extraction::DecisionsClient.new(
        api_key: cfg.gemini_api_key, model: cfg.gemini_decision_model, quota_breaker: quota_breaker.call(deps)
      )
    end

    def self.build_duplicate_matcher(deps)
      require_relative "calendar/duplicate_matcher"
      Calendar::DuplicateMatcher.new(decisions_client: deps[:decisions_client], logger: deps[:logger])
    end

    def self.build_notice_deduplicator(deps)
      require_relative "calendar/notice_deduplicator"
      Calendar::NoticeDeduplicator.new(
        repo: deps[:repo], decisions_client: deps[:decisions_client], logger: deps[:logger]
      )
    end

    def self.build_url_fetcher(cfg, logger)
      require_relative "ingestion/url_fetcher"
      Ingestion::UrlFetcher.new(allowed_hosts: cfg.allowed_newsletter_hosts, logger: logger)
    end

    def self.build_html_extractor
      require_relative "ingestion/html_extractor"
      Ingestion::HtmlExtractor.new
    end

    def self.build_sanitizer
      require_relative "extraction/sanitizer"
      Extraction::Sanitizer.new
    end

    def self.build_ingestion_pipeline(cfg, deps)
      require_relative "ingestion/pipeline"
      Ingestion::Pipeline.new(
        html_extractor: deps[:html_extractor], url_fetcher: deps[:url_fetcher],
        gemini_client: deps[:gemini_client], sanitizer: deps[:sanitizer], repo: deps[:repo],
        model_name: cfg.gemini_model, duplicate_matcher: deps[:duplicate_matcher], logger: deps[:logger]
      )
    end

    def self.build_sync_factory(cfg)
      lambda do |access_token|
        require_relative "calendar/calendar_client"
        require_relative "calendar/sync_service"
        Calendar::SyncService.new(
          calendar_id: cfg.default_calendar_id, calendar_timezone: cfg.calendar_timezone,
          client: Calendar::CalendarClient.new(access_token: access_token)
        )
      end
    end

    # The default lazy path validates DEP_KEYS keys only — never values,
    # since probing `deps[key]` would build every dep and defeat laziness.
    # The plain-Hash override path keeps the full nil-value check.
    def self.validate_deps!(deps)
      unless deps.is_a?(Hash) || deps.is_a?(LazyDeps)
        raise ArgumentError, "Invalid dependency keys (expected a Hash, got #{deps.class})"
      end

      keys = deps.keys
      missing = DEP_KEYS - keys
      unexpected = keys - DEP_KEYS
      nil_values = deps.is_a?(LazyDeps) ? [] : DEP_KEYS.select { |key| deps.key?(key) && deps[key].nil? }
      return deps if missing.empty? && unexpected.empty? && nil_values.empty?

      problems = []
      problems << "missing: #{missing.join(", ")}" unless missing.empty?
      problems << "unexpected: #{unexpected.join(", ")}" unless unexpected.empty?
      problems << "nil values: #{nil_values.join(", ")}" unless nil_values.empty?
      raise ArgumentError, "Invalid dependency keys (#{problems.join("; ")})"
    end
  end
end
