# frozen_string_literal: true

require "bootsnap"
Bootsnap.setup(
  cache_dir: File.expand_path("tmp/cache", __dir__),
  app_root: __dir__,
  development_mode: ENV["RACK_ENV"] == "development",
  load_path_cache: true,
  compile_cache_iseq: true,
  compile_cache_yaml: true,
  readonly: ENV["RACK_ENV"] == "production"
)
require "roda"
Regexp.timeout = 1.0 if Regexp.respond_to?(:timeout=)
require_relative "lib/boot_timing"
require_relative "lib/container"
require_relative "lib/security/static_assets"
require_relative "lib/security/request_guard"
require_relative "lib/security/slow_request"
require_relative "lib/session_keys"
require_relative "lib/app_helpers"
require_relative "lib/view_helpers"
require_relative "lib/routes/demo_handlers"
require_relative "lib/routes/auth_handlers"
require_relative "lib/routes/admin_events_handlers"
require_relative "lib/routes/admin_routines_handlers"
require_relative "lib/routes/admin_newsletters_handlers"
require_relative "lib/routes/admin_settings_handlers"
require_relative "lib/routes/admin_week_handlers"

module SchoolBell
  class App < Roda
    include AppHelpers
    include ViewHelpers
    include DemoHandlers
    include AuthHandlers
    include AdminEventsHandlers
    include AdminRoutinesHandlers
    include AdminNewslettersHandlers
    include AdminSettingsHandlers
    include AdminWeekHandlers

    DepsInjector = Container::DepsInjector

    def self.default_config
      @default_config ||= Config.new
    end

    def self.emit_app_boot(logger)
      started_at, required_at = BootTiming.take
      return if started_at.nil? || required_at.nil?

      finished_at = BootTiming.now
      require_ms = ((required_at - started_at) * 1000).round
      deps_ms = ((finished_at - required_at) * 1000).round
      Security::SafeLog.info(logger, event: "app_boot", message: "App boot complete",
                                     require_ms: require_ms, deps_ms: deps_ms, boot_ms: require_ms + deps_ms)
    end

    def self.default_deps
      Container.default_deps(default_config)
    end

    def self.rack_app(deps_override = nil)
      Container.validate_deps!(deps_override) if deps_override
      effective_deps = deps_override || default_deps
      cfg = effective_deps[:config]
      ENV["TZ"] = cfg.calendar_timezone
      logger = effective_deps[:logger]
      # Lazy store (BL-021 Phase 1): the Firestore-backed rate-limit store
      # resolves on the first request that is neither /healthz nor a static
      # asset (ADR-024), so boot, /healthz and assets never build the repo.
      # Fail-visible ADR-017 semantics are unchanged for everything else.
      Security::RateLimiter.configure!(
        store: Security::LazyStore.new(-> { effective_deps[:repo].rate_limits }),
        trusted_hops: cfg.trusted_proxy_hops,
        trusted_proxy_cidrs: cfg.trusted_proxy_cidrs,
        scanner_ban_enabled: cfg.scanner_ban_enabled,
        logger: logger
      )
      app_instance = self
      builder = Rack::Builder.new do
        use Security::SlowRequest, logger: logger
        use Security::Headers, logger: logger
        use Security::RequestGuard, allowed_hosts: cfg.allowed_hosts,
                                    trusted_proxy_cidrs: cfg.trusted_proxy_cidrs, logger: logger
        use Security::BodySizeLimiter, logger: logger
        use Security::RateLimitGuard, logger: logger
        use Rack::Attack
        use(DepsInjector, deps_override) if deps_override
        run app_instance.freeze.app
      end
      rack_app = builder.to_app
      emit_app_boot(logger)
      rack_app
    end

    plugin :sessions,
           secret: default_config.session_secret,
           key: "__session",
           max_seconds: 7 * 86_400,
           max_idle_seconds: 86_400,
           cookie_options: { httponly: true, same_site: :lax, secure: default_config.production? }
    plugin :error_handler do |e|
      if e.is_a?(Roda::RodaPlugins::RouteCsrf::InvalidToken)
        deps[:logger].warn(event: "csrf_rejected", message: "CSRF token verification failed",
                           method: request.request_method, path: request.path)
        response.status = 403
        # A plain form has left its page. A button on a card hasn't.
        "This page is out of date. #{htmx_request? ? "Refresh" : "Go back, refresh"} it and try again."
      elsif e.is_a?(Rack::BadRequest)
        deps[:logger].warn(event: "invalid_request_params", message: e.message, error_class: e.class.name)
        response.status = 400
        "Bad Request"
      else
        deps[:logger].error(event: "unhandled_error", message: e.message, error_class: e.class.name)
        response.status = 500
        "Internal Server Error"
      end
    end
    plugin :route_csrf,
           check_header: true,
           require_request_specific_tokens: false,
           csrf_failure: :raise
    plugin :render, engine: "erb", views: File.expand_path("views", __dir__), escape: true
    plugin :public, root: File.expand_path("public", __dir__)
    plugin :json
    plugin :halt
    plugin :head

    def deps
      env["schoolbell.deps"] || self.class.default_deps
    end

    def htmx_request?
      env["HTTP_HX_REQUEST"] == "true"
    end

    def current_sub
      session[SessionKeys::SUB]
    end

    def authenticated_session?(fresh: false)
      sub = current_sub
      email = session[SessionKeys::EMAIL].to_s.downcase
      return false if sub.nil? || sub.to_s.empty? || email.empty?

      return false unless Security::TokenCompare.secure_match_any?(email, deps[:config].allowed_emails)

      session[SessionKeys::VERSION].to_i >= deps[:repo].session_min_version(sub, fresh: fresh)
    end

    route do |r|
      r.public if Security::StaticAssets.serve_path?(r.remaining_path)
      r.root { r.redirect(authenticated_session? ? first_page : "/demo") }
      r.get("healthz") { { "status" => "ok" } }
      r.on("demo") { handle_demo_routes(r) }
      r.on("auth") { handle_auth_routes(r) }
      unless authenticated_session?(fresh: !(r.get? || r.head?))
        SessionKeys::AUTHENTICATED.each { |key| session.delete(key) }
        unless r.get? || r.head?
          deps[:logger].warn(event: "unauthorized_mutation", message: "Unauthenticated mutation rejected",
                             method: r.request_method, path: r.path)
          halt_signed_out(r)
        end
        r.redirect "/auth/login"
      end
      r.on "admin" do
        r.get("queue") { r.redirect "/events" }
        r.get("sources") { r.redirect "/newsletters" }
        r.get("settings") { r.redirect "/settings" }
      end
      check_csrf!
      r.on("routines") { handle_admin_routines(r) }
      r.on("newsletters") { handle_admin_newsletters(r) }
      r.on("settings") { handle_admin_settings(r) }
      r.on("week") { handle_admin_week(r) }
      handle_admin_events(r)
    end
  end
end
