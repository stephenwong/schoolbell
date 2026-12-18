# frozen_string_literal: true

require "roda"
require_relative "lib/app_helpers"
require_relative "lib/view_helpers"
require_relative "lib/route_handlers"

module SchoolBell
  class App < Roda
    include AppHelpers
    include ViewHelpers
    include DemoHandlers
    include AuthHandlers
    include AdminHandlers

    def self.default_config
      @default_config ||= Config.new
    end

    def self.default_deps
      @default_deps ||= build_default_deps(default_config)
    end

    def self.build_default_deps(cfg)
      firestore = Google::Cloud::Firestore.new(project_id: cfg.firestore_project_id)
      repo = Store::FirestoreRepo.new(client: firestore, prefix: cfg.firestore_prefix)
      cipher = Auth::TokenCipher.new(key: cfg.token_encryption_key, key_version: 1)
      oauth = build_oauth(cfg, cipher, repo)
      quota = Ingestion::QuotaBreaker.new(firestore: firestore, max_daily_calls: cfg.max_daily_gemini_calls,
                                          prefix: cfg.firestore_prefix)
      gemini = Extraction::GeminiClient.new(api_key: cfg.gemini_api_key, model: cfg.gemini_model, quota_breaker: quota)

      {
        config: cfg, logger: Security::LogRedactor.new, repo: repo, token_cipher: cipher, oauth: oauth,
        url_fetcher: Ingestion::UrlFetcher.new, html_extractor: Ingestion::HtmlExtractor.new,
        gemini_client: gemini, sanitizer: Extraction::Sanitizer.new,
        sync_service_factory: build_sync_factory(cfg)
      }
    end

    def self.build_oauth(cfg, cipher, repo)
      gate = Auth::AllowlistGate.new(cfg.allowed_emails)
      Auth::GoogleOAuth.new(
        client_id: cfg.google_client_id, client_secret: cfg.google_client_secret,
        redirect_uri: cfg.oauth_redirect_uri, allowlist_gate: gate, token_cipher: cipher, repo: repo
      )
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

    def self.rack_app(deps_override = nil)
      Security::RateLimiter.configure!
      default_deps unless deps_override
      app_instance = self
      injector = deps_injector
      Rack::Builder.new do
        use Security::Headers
        use Rack::Attack
        use(injector, deps_override) if deps_override
        run app_instance.freeze.app
      end
    end

    def self.deps_injector
      Class.new do
        def initialize(app, deps)
          @app = app
          @deps = deps
        end

        def call(env)
          env["schoolbell.deps"] = @deps
          @app.call(env)
        end
      end
    end

    plugin :sessions,
           secret: default_config.session_secret,
           key: "schoolbell.session",
           cookie_options: { httponly: true, same_site: :lax, secure: default_config.production? }
    plugin :route_csrf,
           check_header: true,
           require_request_specific_tokens: false,
           csrf_failure: :empty_403 # rubocop:disable Naming/VariableNumber
    plugin :render, engine: "erb", views: File.expand_path("views", __dir__), escape: true
    plugin :public, root: File.expand_path("public", __dir__)
    plugin :json
    plugin :halt

    def deps
      env["schoolbell.deps"] || self.class.default_deps
    end

    def htmx_request?
      env["HTTP_HX_REQUEST"] == "true"
    end

    def current_sub
      session["sub"]
    end

    route do |r|
      r.public
      r.root { r.redirect(current_sub ? "/events" : "/demo") }
      r.get("healthz") { { "status" => "ok" } }
      r.on("demo") { handle_demo_routes(r) }
      r.on("auth") { handle_auth_routes(r) }
      r.on "admin" do
        r.get("queue") { r.redirect "/events" }
        r.get("sources") { r.redirect "/newsletters" }
        r.get("settings") { r.redirect "/settings" }
      end
      r.redirect "/auth/login" unless current_sub
      check_csrf!
      handle_admin_routes(r)
    end
  end
end
