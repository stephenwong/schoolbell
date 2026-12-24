# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe SchoolBell::App do
  include_context "rack app with fake deps"

  describe "Auth flow (/auth/login, /auth/callback, /auth/logout, /auth/disconnect)" do
    def attempt_oauth_callback_raising(error_class, message, state: "s1")
      stub_oauth_authorization_url(mocks[:oauth])
      allow(mocks[:oauth]).to receive(:exchange_code).and_raise(error_class, message)

      get "/auth/login"
      get "/auth/callback", code: "c1", state: state
    end

    it "uses a fresh session revocation read when establishing a new login session" do
      expect(deps[:repo]).to receive(:session_min_version).with("sub-parent-1", fresh: true).and_call_original
      sign_in_via_callback(mocks[:oauth])
    end

    it "rejects a cross-instance revoked session on mutations with a fresh read while GETs may lag" do
      signed_in = signed_in_csrf_and_cookie(path: "/events")
      old_cookie = signed_in[:cookie]
      csrf = signed_in[:csrf]

      revoke_sessions_from_other_instance("sub-parent-1")

      get "/events", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(200)

      post "/notices/skip_remaining", {}, { "HTTP_COOKIE" => old_cookie, "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(401)
    end

    it "requires a fresh revocation read for logout via require_authenticated_mutation!" do
      csrf = signed_in_csrf_and_cookie(path: "/settings")[:csrf]

      revoke_sessions_from_other_instance("sub-parent-1")

      post "/auth/logout", {}, { "HTTP_X_CSRF_TOKEN" => csrf }
      expect(last_response.status).to eq(401)
    end

    it "does not commit a partial session when the fresh revocation read fails" do
      stub_oauth_callback(
        mocks[:oauth], sub: "sub-parent-1", email: "parent1@household.test",
                       access_token: "ya29.test", refresh_token_present: true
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
      stub_oauth_callback(
        mocks[:oauth], sub: "sub-new", email: "parent1@household.test",
                       access_token: "ya29.t", refresh_token_present: false,
                       expect_call: true, reconsent: false
      )
      allow(mocks[:oauth]).to receive(:refresh_token_present?).with(sub: "sub-new").and_return(false)

      get "/auth/login"
      get "/auth/callback", code: "c1", state: "s1"

      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")
    end

    it "triggers reconsent when a stored token record exists but has no encrypted refresh token" do
      stub_oauth_callback(
        mocks[:oauth], sub: "sub-new", email: "parent1@household.test",
                       access_token: "ya29.t", refresh_token_present: false,
                       expect_call: true, reconsent: false
      )
      allow(mocks[:oauth]).to receive(:refresh_token_present?).with(sub: "sub-new").and_return(false)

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
      seed_oauth_token(sub: "sub-parent-1")

      csrf = signed_in_csrf_and_cookie(path: "/settings")[:csrf]

      post_with_csrf("/auth/logout", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/demo")
      expect(deps[:repo].get_oauth_token("sub-parent-1")).not_to be_nil

      csrf = signed_in_csrf_and_cookie(path: "/settings")[:csrf]
      allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present)
        .with(sub: "sub-parent-1").and_return("rt-secret")
      expect(mocks[:oauth]).to receive(:revoke).with("rt-secret").and_return(true)

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
    end

    it "handles DecryptionError cleanly during disconnect" do
      seed_oauth_token(
        sub: "sub-parent-1",
        encrypted: { ciphertext: "bad", iv: "bad", auth_tag: "bad", key_version: 1 }
      )
      csrf = signed_in_csrf_and_cookie(path: "/settings")[:csrf]
      allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present)
        .with(sub: "sub-parent-1")
        .and_raise(SchoolBell::Auth::DecryptionError, "bad token")

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
    end

    it "warns (without token material) when disconnect cannot decrypt the stored token" do
      seed_oauth_token(
        sub: "sub-parent-1",
        encrypted: { ciphertext: "bad", iv: "bad", auth_tag: "bad", key_version: 1 }
      )
      csrf = signed_in_csrf_and_cookie(path: "/settings")[:csrf]
      allow(deps[:logger]).to receive(:warn).and_call_original
      allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present)
        .with(sub: "sub-parent-1")
        .and_raise(SchoolBell::Auth::DecryptionError, "bad token")

      post_with_csrf("/auth/disconnect", csrf: csrf)

      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
      expect(deps[:logger]).to have_received(:warn).with(
        hash_including(event: "auth_disconnect_decrypt_failed", user_sub: "sub-parent-1",
                       error_class: "SchoolBell::Auth::DecryptionError")
      )
    end

    it "revokes sessions and clears the session when disconnect deletion fails" do
      signed_in = signed_in_csrf_and_cookie(path: "/settings")
      old_cookie = signed_in[:cookie]
      csrf = signed_in[:csrf]
      allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present)
        .with(sub: "sub-parent-1").and_return(nil)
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
      csrf = signed_in_csrf_and_cookie(path: "/settings")[:csrf]
      allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present)
        .with(sub: "sub-parent-1").and_return(nil)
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
      seed_oauth_token(sub: "sub-parent-1")

      csrf = signed_in_csrf_and_cookie(path: "/settings")[:csrf]
      allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present)
        .with(sub: "sub-parent-1").and_return("rt-secret")
      expect(mocks[:oauth]).to receive(:revoke).with("rt-secret").and_return(false)
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "auth_revoke_failed"))

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_oauth_token("sub-parent-1")).to be_nil
    end

    it "logs out and redirects when the session email is no longer allowlisted" do
      stub_oauth_callback(
        mocks[:oauth], sub: "sub-removed", email: "removed@household.test",
                       access_token: "ya29.test", refresh_token_present: true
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
      stub_oauth_authorization_url(mocks[:oauth])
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
      signed_in = signed_in_csrf_and_cookie(path: "/settings")
      old_cookie = signed_in[:cookie]
      csrf = signed_in[:csrf]

      post_with_csrf("/auth/logout", csrf: csrf)
      expect(last_response.status).to eq(302)

      get "/events", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")

      sign_in_via_callback(mocks[:oauth])
      get "/events"
      expect(last_response.status).to eq(200)
    end

    it "signs out the account's other devices after the last sign-out record has expired" do
      mocks[:store]["test_session_revocations"] = {
        "sub-parent-1" => { min_version: (Time.now - (9 * 86_400)).to_i }
      }
      other_device = signed_in_csrf_and_cookie(path: "/settings")[:cookie]
      mocks[:store]["test_session_revocations"].clear

      post_with_csrf("/auth/logout", csrf: signed_in_csrf_and_cookie(path: "/settings")[:csrf])

      get "/events", {}, "HTTP_COOKIE" => other_device
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "rejects replayed session cookie after disconnect" do
      signed_in = signed_in_csrf_and_cookie(path: "/settings")
      old_cookie = signed_in[:cookie]
      csrf = signed_in[:csrf]
      allow(mocks[:oauth]).to receive(:decrypt_refresh_token_if_present)
        .with(sub: "sub-parent-1").and_return(nil)

      post_with_csrf("/auth/disconnect", csrf: csrf)
      expect(last_response.status).to eq(302)

      get "/events", {}, "HTTP_COOKIE" => old_cookie
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "returns 401 for unauthenticated POST requests instead of redirecting" do
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "unauthorized_mutation")).twice

      post "/notices/skip_remaining"
      expect(last_response.status).to eq(401)
      expect(last_response.body).to include("Your sign-in has expired", 'href="/auth/login"')

      # Part of a page is being replaced, so the page's own script adds the link.
      post "/notices/skip_remaining", {}, "HTTP_HX_REQUEST" => "true"
      expect(last_response.status).to eq(401)
      expect(last_response.body).to eq("Your sign-in has expired, so nothing was changed.")
    end

    it "serves GET /favicon.ico and /favicon.svg with 200 without redirecting" do
      get "/favicon.ico"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to be_empty

      get "/favicon.svg"
      expect(last_response.status).to eq(200)
      expect(last_response.headers["content-type"]).to include("image/svg+xml")
      expect(last_response.body).to include("<svg")
    end

    it "links versioned favicon assets in the layout head" do
      get "/demo"
      expect(last_response.status).to eq(200)
      expect(last_response.body)
        .to match(%r{<link rel="icon" href="/favicon\.svg\?v=[0-9a-f]{12}" type="image/svg\+xml">})
      expect(last_response.body).to match(%r{<link rel="icon" href="/favicon\.ico\?v=[0-9a-f]{12}" sizes="32x32">})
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
      stub_oauth_authorization_url(mocks[:oauth])
      expect(mocks[:oauth]).not_to receive(:exchange_code)

      now = Time.now
      allow(Time).to receive(:now).and_return(now)
      get "/auth/login"

      allow(Time).to receive(:now).and_return(now + 301)
      get "/auth/callback", code: "c1", state: "s1"
      expect(last_response.status).to eq(403)
    end

    it "logs csrf_rejected and says that the page is out of date on CSRF failure" do
      sign_in_via_callback(mocks[:oauth])
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "csrf_rejected"))

      post "/notices/skip_remaining"
      expect(last_response.status).to eq(403)
      expect(last_response.body).to eq("This page is out of date. Go back, refresh it and try again.")
    end

    it "doesn't say to go back after a button on a card, which stays on its page" do
      sign_in_via_callback(mocks[:oauth])

      post "/notices/skip_remaining", {}, "HTTP_HX_REQUEST" => "true"
      expect(last_response.status).to eq(403)
      expect(last_response.body).to eq("This page is out of date. Refresh it and try again.")
    end

    it "redirects / to /demo when session is revoked" do
      old_cookie = signed_in_csrf_and_cookie(path: "/settings")[:cookie]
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

    it "returns 400 for a form that was cut off or is malformed" do
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "invalid_request_params"))

      post "/demo/notices/skip_remaining", "--x\r\nfoo", "CONTENT_TYPE" => "multipart/form-data; boundary=x"
      expect(last_response.status).to eq(400)
    end

    it "rejects a sign-in code that is not valid UTF-8 like any other bad code" do
      get "/auth/callback?code=%FF&state=s1"
      expect(last_response.status).to eq(403)

      stub_oauth_authorization_url(mocks[:oauth])
      expect(mocks[:oauth]).to receive(:exchange_code).with(hash_including(code: "a"))
                                                      .and_raise(SchoolBell::Auth::OAuthError, "bad code")
      get "/auth/login"
      get "/auth/callback?code=a%FF&state=s1"
      expect(last_response.status).to eq(403)
    end

    it "returns 400 and logs invalid_request_params for invalid UTF-8 query parameter names" do
      expect(deps[:logger]).to receive(:warn)
        .with(hash_including(event: "invalid_request_params")).and_call_original
      expect { get "/auth/login?x%FF=1&x%FF[]=2" }.not_to raise_error
      expect(last_response.status).to eq(400)
    end
  end
end
