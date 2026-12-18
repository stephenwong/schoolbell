# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe SchoolBell::App do
  include Rack::Test::Methods
  include FakeDepsHelper

  let(:built) { build_test_deps }
  let(:deps) { built[0] }
  let(:mocks) { built[1] }
  let(:app) { described_class.rack_app(deps) }

  describe "GET /healthz" do
    it "returns 200 JSON without touching Firestore or Gemini" do
      get "/healthz"
      expect(last_response.status).to eq(200)
      expect(JSON.parse(last_response.body)).to eq({ "status" => "ok" })
      expect(last_response.headers["x-frame-options"]).to eq("DENY")
      expect(last_response.headers["content-security-policy"]).to include("script-src 'self'")
    end
  end

  describe "GET /" do
    it "redirects unauthenticated visitors to /demo and signed-in users to /admin/queue" do
      get "/"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/demo")

      sign_in_via_callback(mocks[:oauth])
      get "/"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/admin/queue")
    end
  end

  describe "Auth flow (/auth/login, /auth/callback, /auth/logout, /auth/disconnect)" do
    it "redirects to Google OAuth and exchanges code on callback" do
      sign_in_via_callback(mocks[:oauth], sub: "sub-123", refresh_token_present: true)

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/admin/queue")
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

    it "returns 403 and clears session when allowlist rejects login" do
      allow(mocks[:oauth]).to receive(:authorization_url).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth", state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      allow(mocks[:oauth]).to receive(:exchange_code)
        .and_raise(SchoolBell::Auth::UnauthorizedEmailError, "not allowed")

      get "/auth/login"
      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(403)
      expect(last_response.body).to include("Forbidden")
    end

    it "redirects to reconsent on InsufficientScopeError and returns 403 on generic OAuthError" do
      allow(mocks[:oauth]).to receive(:authorization_url).and_return(
        url: "https://accounts.google.com/o/oauth2/v2/auth", state: "s1", nonce: "n1", code_verifier: "cv1"
      )
      allow(mocks[:oauth]).to receive(:exchange_code)
        .and_raise(SchoolBell::Auth::InsufficientScopeError, "missing calendar")

      get "/auth/login"
      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")

      allow(mocks[:oauth]).to receive(:exchange_code)
        .and_raise(SchoolBell::Auth::StateMismatchError, "bad state")
      get "/auth/login"
      get "/auth/callback", code: "c1", state: "bad"
      expect(last_response.status).to eq(403)
    end

    it "logs out without deleting OAuth token and disconnects with revoke + delete" do
      encrypted = deps[:token_cipher].encrypt("rt-secret", sub: "sub-parent-1")
      deps[:repo].upsert_oauth_token(
        sub: "sub-parent-1", email: "parent1@household.test", encrypted_refresh_token: encrypted
      )

      sign_in_via_callback(mocks[:oauth])
      get "/admin/settings"
      csrf = extract_csrf_token(last_response.body)

      post "/auth/logout", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/demo")
      expect(deps[:repo].get_oauth_token("sub-parent-1")).not_to be_nil

      sign_in_via_callback(mocks[:oauth])
      get "/admin/settings"
      csrf = extract_csrf_token(last_response.body)
      expect(mocks[:oauth]).to receive(:revoke).with("rt-secret").and_return(true)

      post "/auth/disconnect", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
    end

    it "handles DecryptionError cleanly during disconnect and builds default deps" do
      deps[:repo].upsert_oauth_token(
        sub: "sub-parent-1", email: "parent1@household.test",
        encrypted_refresh_token: { ciphertext: "bad", iv: "bad", auth_tag: "bad", key_version: 1 }
      )
      sign_in_via_callback(mocks[:oauth])
      get "/admin/settings"
      csrf = extract_csrf_token(last_response.body)

      post "/auth/disconnect", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil

      allow(Google::Cloud::Firestore).to receive(:new).and_return(double("firestore"))
      built_deps = described_class.build_default_deps(deps[:config])
      expect(built_deps[:gemini_client]).to be_a(SchoolBell::Extraction::GeminiClient)
      cal_sync = built_deps[:sync_service_factory].call("ya29.tok")
      expect(cal_sync).to be_a(SchoolBell::Calendar::SyncService)
    end
  end
end
