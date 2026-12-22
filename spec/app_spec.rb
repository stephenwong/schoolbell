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
      expect(last_response.status).to eq(204)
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

      get "/demo"
      expect(last_response.status).to eq(503)
      expect(last_response.headers["content-security-policy"]).to include("script-src 'self'")
      expect(last_response.headers["cache-control"]).to eq("no-store, private")
    end
  end

  describe "Process timezone boot configuration" do
    it "sets ENV['TZ'] from the configured calendar timezone when building the rack app" do
      original = ENV.fetch("TZ", nil)
      ENV["TZ"] = "UTC"
      allow(deps[:config]).to receive(:calendar_timezone).and_return("Australia/Sydney")

      SchoolBell::App.rack_app(deps)
      expect(ENV.fetch("TZ", nil)).to eq("Australia/Sydney")
    ensure
      ENV["TZ"] = original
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

  describe "Boot validation of deps overrides" do
    it "raises before TZ, limiter, or default-deps side effects when an override value is nil" do
      original_tz = ENV.fetch("TZ", nil)
      ENV["TZ"] = "UTC"
      expect(SchoolBell::Container).not_to receive(:build_default_deps)
      expect(SchoolBell::Security::RateLimiter).not_to receive(:configure!)

      expect { SchoolBell::App.rack_app(deps.merge(repo: nil)) }
        .to raise_error(ArgumentError, /nil values: repo/)
      expect(ENV.fetch("TZ", nil)).to eq("UTC")
    ensure
      ENV["TZ"] = original_tz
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
    it "backs Rack::Attack with the repo's shared Firestore rate-limit store" do
      _app = app

      expect(Rack::Attack.cache.store).to be_a(SchoolBell::Store::RateLimitStore)
      expect(Rack::Attack.cache.store).to equal(deps[:repo].rate_limits)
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

  describe "Auth flow (/auth/login, /auth/callback, /auth/logout, /auth/disconnect)" do
    def attempt_oauth_callback_raising(error_class, message, state: "s1")
      allow(mocks[:oauth]).to receive(:authorization_url).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth", state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      allow(mocks[:oauth]).to receive(:exchange_code).and_raise(error_class, message)

      get "/auth/login"
      get "/auth/callback", code: "c1", state: state
    end

    it "uses a fresh session revocation read when establishing a new login session" do
      expect(deps[:repo]).to receive(:session_min_version).with("sub-parent-1", fresh: true).and_call_original
      sign_in_via_callback(mocks[:oauth])
    end

    it "rejects a cross-instance revoked session on mutations with a fresh read while GETs may lag" do
      sign_in_via_callback(mocks[:oauth])
      old_cookie = last_response.headers["set-cookie"].split(";").first
      csrf = csrf_token_for("/events")

      other_store = SchoolBell::Store::SessionRevocationStore.new(
        client: FakeFirestore::Client.new(mocks[:store]), prefix: deps[:config].firestore_prefix
      )
      other_store.bump!("sub-parent-1")

      get "/events", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(200)

      post "/notices/skip_remaining", {}, { "HTTP_COOKIE" => old_cookie, "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(401)
    end

    it "requires a fresh revocation read for logout via require_authenticated_mutation!" do
      sign_in_via_callback(mocks[:oauth])
      csrf = csrf_token_for("/settings")

      other_store = SchoolBell::Store::SessionRevocationStore.new(
        client: FakeFirestore::Client.new(mocks[:store]), prefix: deps[:config].firestore_prefix
      )
      other_store.bump!("sub-parent-1")

      post "/auth/logout", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(401)
    end

    it "does not commit a partial session when the fresh revocation read fails" do
      allow(mocks[:oauth]).to receive(:authorization_url).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1",
        state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      allow(mocks[:oauth]).to receive(:exchange_code).and_return(
        sub: "sub-parent-1", email: "parent1@household.test", access_token: "ya29.test",
        expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
        refresh_token_present: true
      )
      allow(deps[:repo]).to receive(:session_min_version) do |_sub, fresh: false|
        raise StandardError, "firestore boom" if fresh

        0
      end

      get "/auth/login"
      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(500)

      get "/events"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "redirects to Google OAuth and exchanges code on callback" do
      sign_in_via_callback(mocks[:oauth], sub: "sub-123", refresh_token_present: true)

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
      expect(last_response.headers["set-cookie"]).to start_with("__session=")
      expect(last_response.headers["set-cookie"]).not_to include("ya29.test")
    end

    it "triggers 2-step reconsent when refresh_token is missing and none is stored in Firestore" do
      expect(mocks[:oauth]).to receive(:authorization_url).with(reconsent: false).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1",
        state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      expect(mocks[:oauth]).to receive(:exchange_code).and_return(
        sub: "sub-new", email: "parent1@household.test", access_token: "ya29.t",
        expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
        refresh_token_present: false
      )

      get "/auth/login"
      get "/auth/callback", code: "c1", state: "s1"

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")
    end

    it "triggers reconsent when a stored token record exists but has no encrypted refresh token" do
      expect(mocks[:oauth]).to receive(:authorization_url).with(reconsent: false).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1",
        state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      expect(mocks[:oauth]).to receive(:exchange_code).and_return(
        sub: "sub-new", email: "parent1@household.test", access_token: "ya29.t",
        expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
        refresh_token_present: false
      )
      allow(deps[:repo]).to receive(:get_oauth_token).with("sub-new").and_return(
        sub: "sub-new", email: "parent1@household.test", encrypted_refresh_token: nil
      )

      get "/auth/login"
      get "/auth/callback", code: "c1", state: "s1"

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")
    end

    it "returns 403 and clears session when allowlist rejects login" do
      attempt_oauth_callback_raising(SchoolBell::Auth::UnauthorizedEmailError, "not allowed")

      expect(last_response.status).to eq(403)
      expect(last_response.body).to include("Forbidden")
    end

    it "redirects to reconsent on InsufficientScopeError and returns 403 on generic OAuthError" do
      attempt_oauth_callback_raising(SchoolBell::Auth::InsufficientScopeError, "missing calendar")
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")

      attempt_oauth_callback_raising(SchoolBell::Auth::StateMismatchError, "bad state", state: "bad")
      expect(last_response.status).to eq(403)
    end

    it "logs out without deleting OAuth token and disconnects with revoke + delete" do
      encrypted = deps[:token_cipher].encrypt("rt-secret", sub: "sub-parent-1")
      deps[:repo].upsert_oauth_token(
        sub: "sub-parent-1", email: "parent1@household.test", encrypted_refresh_token: encrypted
      )

      sign_in_via_callback(mocks[:oauth])
      csrf = csrf_token_for("/settings")

      post_with_csrf("/auth/logout", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/demo")
      expect(deps[:repo].get_oauth_token("sub-parent-1")).not_to be_nil

      sign_in_via_callback(mocks[:oauth])
      csrf = csrf_token_for("/settings")
      expect(mocks[:oauth]).to receive(:revoke).with("rt-secret").and_return(true)

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
    end

    it "handles DecryptionError cleanly during disconnect" do
      deps[:repo].upsert_oauth_token(
        sub: "sub-parent-1", email: "parent1@household.test",
        encrypted_refresh_token: { ciphertext: "bad", iv: "bad", auth_tag: "bad", key_version: 1 }
      )
      sign_in_via_callback(mocks[:oauth])
      csrf = csrf_token_for("/settings")

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
    end

    it "warns (without token material) when disconnect cannot decrypt the stored token" do
      deps[:repo].upsert_oauth_token(
        sub: "sub-parent-1", email: "parent1@household.test",
        encrypted_refresh_token: { ciphertext: "bad", iv: "bad", auth_tag: "bad", key_version: 1 }
      )
      sign_in_via_callback(mocks[:oauth])
      csrf = csrf_token_for("/settings")
      allow(deps[:logger]).to receive(:warn).and_call_original

      post_with_csrf("/auth/disconnect", csrf: csrf)

      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
      expect(deps[:logger]).to have_received(:warn).with(
        hash_including(event: "auth_disconnect_decrypt_failed", user_sub: "sub-parent-1",
                       error_class: "SchoolBell::Auth::DecryptionError")
      )
    end

    it "revokes sessions and clears the session when disconnect deletion fails" do
      sign_in_via_callback(mocks[:oauth])
      old_cookie = last_response.headers["set-cookie"].split(";").first
      csrf = csrf_token_for("/settings")
      allow(deps[:repo]).to receive(:delete_oauth_token).and_raise(StandardError, "firestore boom")

      post_with_csrf("/auth/disconnect", csrf: csrf)

      expect(last_response.status).to eq(500)
      expect(deps[:repo].session_min_version("sub-parent-1", fresh: true)).to be > 0

      get "/events"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")

      get "/events", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "clears the session and logs when session revocation fails during disconnect" do
      sign_in_via_callback(mocks[:oauth])
      csrf = csrf_token_for("/settings")
      allow(deps[:repo]).to receive(:revoke_sessions!).and_raise(StandardError, "firestore boom")
      allow(deps[:logger]).to receive(:warn).and_call_original

      post_with_csrf("/auth/disconnect", csrf: csrf)

      expect(last_response.status).to eq(302)
      expect(deps[:logger]).to have_received(:warn).with(
        hash_including(event: "auth_disconnect_revoke_failed", user_sub: "sub-parent-1",
                       error_class: "StandardError")
      )

      get "/events"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "logs a warning when Google token revocation returns false during disconnect" do
      encrypted = deps[:token_cipher].encrypt("rt-secret", sub: "sub-parent-1")
      deps[:repo].upsert_oauth_token(
        sub: "sub-parent-1", email: "parent1@household.test", encrypted_refresh_token: encrypted
      )
      sign_in_via_callback(mocks[:oauth])
      csrf = csrf_token_for("/settings")
      expect(mocks[:oauth]).to receive(:revoke).with("rt-secret").and_return(false)
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "auth_revoke_failed"))

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
    end

    it "logs out and redirects when the session email is no longer allowlisted" do
      allow(mocks[:oauth]).to receive(:authorization_url).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth?state=s1",
        state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      allow(mocks[:oauth]).to receive(:exchange_code).and_return(
        sub: "sub-removed", email: "removed@household.test", access_token: "ya29.test",
        expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
        refresh_token_present: true
      )
      get "/auth/login"
      get "/auth/callback", code: "c1", state: "s1"
      get "/events"

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "returns 500 via error_handler and logs redacted error on unhandled exceptions" do
      sign_in_via_callback(mocks[:oauth])
      allow(deps[:repo]).to receive(:list_notices).and_raise(StandardError, "boom")
      expect(deps[:logger]).to receive(:error).with(hash_including(event: "unhandled_error"))

      get "/events"
      expect(last_response.status).to eq(500)
    end

    it "preserves in-progress OAuth state when an unauthenticated request hits the auth gate" do
      allow(mocks[:oauth]).to receive(:authorization_url).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth", state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      expect(mocks[:oauth]).to receive(:exchange_code).with(
        code: "c1", state: "s1", expected_state: "s1", expected_nonce: "n1", code_verifier: "cv1"
      ).and_return(
        sub: "sub-parent-1", email: "parent1@household.test", access_token: "ya29.test",
        expires_in: 3600, scope: "openid email profile https://www.googleapis.com/auth/calendar.events",
        refresh_token_present: true
      )

      get "/auth/login"
      get "/events"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")

      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
    end

    it "rejects replayed session cookie after logout and allows fresh login" do
      sign_in_via_callback(mocks[:oauth])
      old_cookie = last_response.headers["set-cookie"].split(";").first
      csrf = csrf_token_for("/settings")

      post_with_csrf("/auth/logout", csrf: csrf)
      expect(last_response.status).to eq(302)

      get "/events", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")

      sign_in_via_callback(mocks[:oauth])
      get "/events"
      expect(last_response.status).to eq(200)
    end

    it "rejects replayed session cookie after disconnect" do
      sign_in_via_callback(mocks[:oauth])
      old_cookie = last_response.headers["set-cookie"].split(";").first
      csrf = csrf_token_for("/settings")

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)

      get "/events", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "returns 401 for unauthenticated POST requests instead of redirecting" do
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "unauthorized_mutation"))

      post "/notices/skip_remaining"
      expect(last_response.status).to eq(401)
    end

    it "returns 204 for GET /favicon.ico without redirecting" do
      get "/favicon.ico"
      expect(last_response.status).to eq(204)
    end

    it "rejects unauthenticated POST /auth/logout and /auth/disconnect without touching repo" do
      expect(deps[:repo]).not_to receive(:revoke_sessions!)
      expect(mocks[:oauth]).not_to receive(:revoke)
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "session_revoked_rejected")).twice

      csrf = csrf_token_for("/demo")
      post_with_csrf("/auth/logout", csrf: csrf)
      expect(last_response.status).to eq(401)

      csrf = csrf_token_for("/demo")
      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(401)
    end

    it "does not log out an authenticated session on a rejected or stale OAuth callback" do
      sign_in_via_callback(mocks[:oauth])
      expect(last_response.status).to eq(302)

      get "/auth/callback", error: "access_denied", state: "s1"
      expect(last_response.status).to eq(403)

      get "/events"
      expect(last_response.status).to eq(200)

      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(403)

      get "/events"
      expect(last_response.status).to eq(200)
    end

    it "rejects OAuth callback with error param or blank code before exchanging code" do
      expect(mocks[:oauth]).not_to receive(:exchange_code)

      get "/auth/callback", error: "access_denied", state: "s1"
      expect(last_response.status).to eq(403)

      get "/auth/callback", code: "   ", state: "s1"
      expect(last_response.status).to eq(403)
    end

    it "rejects OAuth callback when oauth_started_at is missing before exchanging code" do
      expect(mocks[:oauth]).not_to receive(:exchange_code)

      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(403)
    end

    it "rejects OAuth callback when oauth_started_at is older than 300 seconds" do
      allow(mocks[:oauth]).to receive(:authorization_url).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth", state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      expect(mocks[:oauth]).not_to receive(:exchange_code)

      now = Time.now
      allow(Time).to receive(:now).and_return(now)
      get "/auth/login"

      allow(Time).to receive(:now).and_return(now + 301)
      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(403)
    end

    it "logs csrf_rejected and returns empty 403 on CSRF failure" do
      sign_in_via_callback(mocks[:oauth])
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "csrf_rejected"))

      post "/notices/skip_remaining"
      expect(last_response.status).to eq(403)
      expect(last_response.body).to eq("")
    end

    it "redirects / to /demo when session is revoked" do
      sign_in_via_callback(mocks[:oauth])
      old_cookie = last_response.headers["set-cookie"].split(";").first
      deps[:repo].revoke_sessions!("sub-parent-1")

      get "/", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/demo")
    end

    it "returns 400 Bad Request for malformed query parameters" do
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "invalid_request_params"))

      get "/auth/callback?a[]=1&a[b]=2"
      expect(last_response.status).to eq(400)
    end

    it "returns 400 and logs invalid_request_params for invalid UTF-8 query parameter names" do
      expect(deps[:logger]).to receive(:warn)
        .with(hash_including(event: "invalid_request_params")).and_call_original
      expect { get "/auth/login?x%FF=1&x%FF[]=2" }.not_to raise_error
      expect(last_response.status).to eq(400)
    end
  end

  describe ".build_default_deps" do
    it "wires default production dependencies including GeminiClient and SyncService factory" do
      allow(Google::Cloud::Firestore).to receive(:new)
        .and_return(FakeFirestore::Client.new({}))
      built_deps = SchoolBell::Container.build_default_deps(deps[:config])

      expect(built_deps[:gemini_client]).to be_a(SchoolBell::Extraction::GeminiClient)
      # The nil-override (config.ru) path in rack_app uses default_deps[:repo].rate_limits;
      # this asserts that half of the wiring here and the override half in the
      # "Rate limiter store wiring" spec above.
      expect(built_deps[:repo].rate_limits).to be_a(SchoolBell::Store::RateLimitStore)
      expect(built_deps[:repo].rate_limits.increment("k", 1, expires_in: 60)).to eq(1)
      expect(built_deps[:url_fetcher].instance_variable_get(:@logger)).to eq(built_deps[:logger])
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
