# frozen_string_literal: true

require "roda"
Regexp.timeout = 1.0 if Regexp.respond_to?(:timeout=)
require_relative "lib/container"
require_relative "lib/app_helpers"
require_relative "lib/view_helpers"
require_relative "lib/routes/demo_handlers"
require_relative "lib/routes/auth_handlers"
require_relative "lib/routes/admin_events_handlers"
require_relative "lib/routes/admin_newsletters_handlers"

module SchoolBell
  class App < Roda
    include AppHelpers
    include ViewHelpers
    include DemoHandlers
    include AuthHandlers
    include AdminEventsHandlers
    include AdminNewslettersHandlers

    DepsInjector = Container::DepsInjector

    def self.default_config
      @default_config ||= Config.new
    end

    def self.default_deps
      @default_deps ||= Container.build_default_deps(default_config)
    end

    def self.build_default_deps(cfg)
      Container.build_default_deps(cfg)
    end

    def self.build_oauth(cfg, cipher, repo)
      Container.build_oauth(cfg, cipher, repo)
    end

    def self.build_sync_factory(cfg)
      Container.build_sync_factory(cfg)
    end

    def self.rack_app(deps_override = nil)
      trusted_hops = (deps_override&.dig(:config) || default_config).trusted_proxy_hops
      Security::RateLimiter.configure!(trusted_hops: trusted_hops)
      default_deps unless deps_override
      app_instance = self
      Rack::Builder.new do
        use Security::Headers
        use Security::BodySizeLimiter
        use Rack::Attack
        use(DepsInjector, deps_override) if deps_override
        run app_instance.freeze.app
      end
    end

    plugin :sessions,
           secret: default_config.session_secret,
           key: "__session",
           max_seconds: 7 * 86_400,
           max_idle_seconds: 86_400,
           cookie_options: { httponly: true, same_site: :lax, secure: default_config.production? }
    plugin :error_handler do |e|
      if e.is_a?(Rack::QueryParser::ParameterTypeError) ||
         e.is_a?(Rack::QueryParser::InvalidParameterError) ||
         e.is_a?(Rack::QueryParser::QueryLimitError)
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

    def authenticated_session?
      sub = current_sub
      email = session["email"].to_s.downcase
      return false if sub.nil? || sub.to_s.empty? || email.empty?

      allowed = deps[:config].allowed_emails.any? { |a| Security::TokenCompare.secure_match?(email, a) }
      return false unless allowed

      session["sv"].to_i >= deps[:repo].session_min_version(sub)
    end

    route do |r|
      r.public
      r.root { r.redirect(current_sub ? "/events" : "/demo") }
      r.get("healthz") { { "status" => "ok" } }
      r.on("demo") { handle_demo_routes(r) }
      r.on("auth") { handle_auth_routes(r) }
      unless authenticated_session?
        session.clear
        r.halt 401, "Unauthorized" unless r.get?
        r.redirect "/auth/login"
      end
      r.on "admin" do
        r.get("queue") { r.redirect "/events" }
        r.get("sources") { r.redirect "/newsletters" }
        r.get("settings") { r.redirect "/settings" }
      end
      check_csrf!
      handle_admin_routes(r)
    end
  end
end
