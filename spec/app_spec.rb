# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe SchoolBell::App do
  include_context "rack app with fake deps"

  describe "HEAD request support" do
    it "handles HEAD like GET with an empty body across public, static, and auth routes" do
      head "/healthz"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to eq("")

      head "/favicon.ico"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to eq("")

      head "/favicon.svg"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to eq("")

      head "/css/base.css"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to eq("")

      head "/events"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")

      sign_in_via_callback(mocks[:oauth])
      head "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to eq("")
    end
  end

  describe "GET /healthz" do
    it "returns 200 JSON without touching Firestore or Gemini" do
      get "/healthz"
      expect(last_response.status).to eq(200)
      expect(JSON.parse(last_response.body)).to eq({ "status" => "ok" })
      expect(last_response.headers["x-frame-options"]).to eq("DENY")
      expect(last_response.headers["content-security-policy"]).to include("script-src 'self'")
    end

    it "stays 200 with a raising rate-limit store while other paths get a decorated 503" do
      allow(deps[:repo].rate_limits).to receive(:read).and_raise(StandardError, "firestore unavailable")
      allow(deps[:repo].rate_limits).to receive(:increment).and_raise(StandardError, "firestore unavailable")
      allow(deps[:repo].rate_limits).to receive(:write).and_raise(StandardError, "firestore unavailable")

      get "/healthz"
      expect(last_response.status).to eq(200)

      get "/css/base.css"
      expect(last_response.status).to eq(200)
      expect(last_response.headers["cache-control"]).to start_with("public")

      get "/demo"
      expect(last_response.status).to eq(503)
      expect(last_response.headers["content-security-policy"]).to include("script-src 'self'")
      expect(last_response.headers["cache-control"]).to eq("no-store, private")
    end
  end

  describe "Process timezone boot configuration" do
    it "sets ENV['TZ'] from the configured calendar timezone when building the rack app" do
      ENV["TZ"] = "UTC"
      allow(deps[:config]).to receive(:calendar_timezone).and_return("Australia/Sydney")

      SchoolBell::App.rack_app(deps)
      expect(ENV.fetch("TZ", nil)).to eq("Australia/Sydney")
    end
  end

  describe "Boot with deps override followed by default deps" do
    it "does not raise FrozenError and builds default deps lazily only for the nil call" do
      SchoolBell::Container.instance_variable_set(:@default_deps, nil)
      allow(SchoolBell::Container).to receive(:build_default_deps).and_return(deps)

      SchoolBell::App.rack_app(deps)
      expect(SchoolBell::Container).not_to have_received(:build_default_deps)

      expect { SchoolBell::App.rack_app }.not_to raise_error
      expect(SchoolBell::Container).to have_received(:build_default_deps).once
      expect(SchoolBell::App.default_deps).to equal(deps)
    ensure
      SchoolBell::Container.instance_variable_set(:@default_deps, nil)
    end
  end

  describe "Container.default_deps config ownership" do
    it "raises ArgumentError when called with a different config after building for another" do
      SchoolBell::Container.instance_variable_set(:@default_deps, nil)
      allow(SchoolBell::Container).to receive(:build_default_deps).and_return(deps)
      owner_cfg = deps[:config]
      other_cfg = Object.new

      expect(SchoolBell::Container.default_deps(owner_cfg)).to equal(deps)
      expect(SchoolBell::Container.default_deps(owner_cfg)).to equal(deps)
      expect { SchoolBell::Container.default_deps(other_cfg) }
        .to raise_error(ArgumentError, /different config/)
    ensure
      SchoolBell::Container.instance_variable_set(:@default_deps, nil)
    end
  end

  describe "Boot validation of deps overrides" do
    it "raises before TZ, limiter, or default-deps side effects when an override value is nil" do
      ENV["TZ"] = "UTC"
      expect(SchoolBell::Container).not_to receive(:build_default_deps)
      expect(SchoolBell::Security::RateLimiter).not_to receive(:configure!)

      expect { SchoolBell::App.rack_app(deps.merge(repo: nil)) }
        .to raise_error(ArgumentError, /nil values: repo/)
      expect(ENV.fetch("TZ", nil)).to eq("UTC")
    end

    it "raises ArgumentError for a non-Hash override" do
      expect { SchoolBell::App.rack_app("deps") }.to raise_error(ArgumentError, /Invalid dependency keys/)
      expect { SchoolBell::App.rack_app([]) }.to raise_error(ArgumentError, /Invalid dependency keys/)
    end
  end

  describe "Built rack chain" do
    it "builds the RequestGuard middleware once across multiple requests" do
      expect(SchoolBell::Security::RequestGuard).to receive(:new).once.and_call_original

      get "/healthz"
      get "/healthz"

      expect(last_response.status).to eq(200)
    end
  end

  describe "Rate limiter store wiring" do
    it "backs Rack::Attack with a lazy store delegating to the repo's shared rate-limit store" do
      _app = app

      expect(Rack::Attack.cache.store).to be_a(SchoolBell::Security::LazyStore)
      expect(Rack::Attack.cache.store.increment("k", 1, expires_in: 60)).to eq(1)
      expect(deps[:repo].rate_limits.read("k")).to eq(1)
    end

    it "passes trusted proxy CIDRs to RequestGuard so forged forwarded-host requests are rejected" do
      allow(deps[:config]).to receive(:allowed_hosts).and_return(["schoolbell.example.com"])
      allow(deps[:config]).to receive(:trusted_proxy_cidrs).and_return(["203.0.113.0/24"])

      get "/demo", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                         "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com" }
      expect(last_response.status).to eq(403)

      get "/demo", {}, { "HTTP_HOST" => "schoolbell-prod-abc123-ts.a.run.app",
                         "HTTP_X_FORWARDED_HOST" => "schoolbell.example.com",
                         "HTTP_X_FORWARDED_FOR" => "198.51.100.1, 203.0.113.99" }
      expect(last_response.status).to eq(200)
    end
  end

  describe "Versioned static asset URLs in layout" do
    it "renders content-hashed ?v= query strings for CSS and JS assets" do
      get "/demo"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to match(%r{href="/css/base\.css\?v=[a-f0-9]{12}"})
      expect(last_response.body).to match(%r{src="/js/app\.js\?v=[a-f0-9]{12}"})
      expect(last_response.body).to match(%r{src="/htmx\.min\.js\?v=[a-f0-9]{12}"})
    end
  end

  describe "Static asset serving allowlist" do
    it "serves allowlisted assets and falls through for a post-boot dotfile under public" do
      probe = File.expand_path("../public/.hidden-probe", __dir__)
      File.write(probe, "hidden probe body")

      get "/css/base.css"
      expect(last_response.status).to eq(200)

      get "/.hidden-probe"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
      expect(last_response.body).not_to include("hidden probe body")
    ensure
      File.delete(probe) if probe && File.exist?(probe)
    end

    it "does not serve a post-boot symlink under public" do
      link = File.expand_path("../public/css/symlink-probe.css", __dir__)
      File.symlink("base.css", link)

      get "/css/symlink-probe.css"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    ensure
      File.delete(link) if link && (File.symlink?(link) || File.exist?(link))
    end
  end

  describe "GET /" do
    it "redirects unauthenticated visitors to /demo and signed-in users to /events" do
      get "/"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/demo")

      sign_in_via_callback(mocks[:oauth])
      get "/"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
    end
  end

  describe ".build_default_deps" do
    it "wires default production dependencies including GeminiClient and SyncService factory" do
      allow(SchoolBell::Store::FirestoreRepo).to receive(:build_default_client)
        .with(deps[:config].firestore_project_id, logger: anything)
        .and_return(FakeFirestore::Client.new({}))
      built_deps = SchoolBell::Container.build_default_deps(deps[:config])

      expect(built_deps[:gemini_client]).to be_a(SchoolBell::Extraction::GeminiClient)
      # The nil-override (config.ru) path in rack_app uses default_deps[:repo].rate_limits;
      # this asserts that half of the wiring here and the override half in the
      # "Rate limiter store wiring" spec above.
      expect(built_deps[:repo].rate_limits).to be_a(SchoolBell::Store::RateLimitStore)
      expect(built_deps[:repo].rate_limits.increment("k", 1, expires_in: 60)).to eq(1)
      expect(built_deps[:url_fetcher].instance_variable_get(:@logger)).to eq(built_deps[:logger])
      expect(built_deps[:gemini_client].instance_variable_get(:@quota_breaker))
        .to equal(built_deps[:decisions_client].instance_variable_get(:@quota_breaker))
      cal_sync = built_deps[:sync_service_factory].call("ya29.tok")
      expect(cal_sync).to be_a(SchoolBell::Calendar::SyncService)
      expect(built_deps.keys).to match_array(SchoolBell::Container::DEP_KEYS)
    end

    it "builds fake deps with the same dependency key contract as production" do
      expect(deps.keys).to match_array(SchoolBell::Container::DEP_KEYS)
      expect(SchoolBell::Container.validate_deps!(deps)).to eq(deps)
    end

    it "validates missing and unexpected dependency keys" do
      expect { SchoolBell::Container.validate_deps!(deps.except(:repo)) }
        .to raise_error(ArgumentError, /missing: repo/)
      expect { SchoolBell::Container.validate_deps!(deps.merge(extra_key: true)) }
        .to raise_error(ArgumentError, /unexpected: extra_key/)
      expect { SchoolBell::Container.validate_deps!(deps.except(:repo).merge(extra_key: true)) }
        .to raise_error(ArgumentError) do |error|
          expect(error.message).to include("missing: repo", "unexpected: extra_key")
        end
    end

    it "rejects nil and non-Hash deps with ArgumentError instead of NoMethodError" do
      expect { SchoolBell::Container.validate_deps!(nil) }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
      expect { SchoolBell::Container.validate_deps!("deps") }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
      expect { SchoolBell::Container.validate_deps!([]) }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
    end

    it "rejects nil-valued deps naming the nil-valued keys" do
      expect { SchoolBell::Container.validate_deps!(deps.merge(repo: nil, logger: nil)) }
        .to raise_error(ArgumentError) do |error|
          expect(error.message).to include("Invalid dependency keys (nil values: logger, repo)")
        end
      expect { SchoolBell::Container.validate_deps!(deps.except(:repo).merge(logger: nil)) }
        .to raise_error(ArgumentError) do |error|
          expect(error.message).to include("missing: repo", "nil values: logger")
        end
    end

    it "rejects string-keyed dependency hashes instead of coercing keys" do
      string_keys = SchoolBell::Container::DEP_KEYS.to_h { |key| [key.to_s, true] }

      expect { SchoolBell::Container.validate_deps!(string_keys) }
        .to raise_error(ArgumentError, /missing: config.*unexpected: config/m)
      expect { SchoolBell::Container::DepsInjector.new(nil, string_keys) }
        .to raise_error(ArgumentError, /Invalid dependency keys/)
    end
  end
end
