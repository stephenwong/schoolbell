# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/auth/token_cipher"
require_relative "../../lib/auth/allowlist_gate"
require_relative "../../lib/auth/google_oauth"
require_relative "../support/auth_test_helpers"

RSpec.describe SchoolBell::Auth::GoogleOAuth do
  let(:client_id) { "test-client-id.apps.googleusercontent.com" }
  let(:client_secret) { "test-client-secret" }
  let(:redirect_uri) { "https://schoolbell.example.test/auth/callback" }
  let(:allowlist_gate) { SchoolBell::Auth::AllowlistGate.new(%w[parent1@household.test parent2@household.test]) }
  include AuthTestHelpers

  let(:token_cipher) { build_token_cipher }
  let(:repo) { build_oauth_repo_double }

  let(:oauth) do
    described_class.new(
      client_id: client_id,
      client_secret: client_secret,
      redirect_uri: redirect_uri,
      allowlist_gate: allowlist_gate,
      token_cipher: token_cipher,
      repo: repo
    )
  end

  let(:token_url) { "https://oauth2.googleapis.com/token" }
  let(:revoke_url) { "https://oauth2.googleapis.com/revoke" }

  let(:valid_state) { "state-xyz-789" }
  let(:code_verifier) { "verifier-1234567890" }
  let(:required_scope) { "openid email profile https://www.googleapis.com/auth/calendar.events" }

  def exchange_code_with(client: oauth, **overrides)
    client.exchange_code(
      code: "auth-code-1",
      state: valid_state,
      expected_state: valid_state,
      expected_nonce: valid_nonce,
      code_verifier: code_verifier,
      **overrides
    )
  end

  before do
    stub_jwks
  end

  describe "#authorization_url" do
    it "builds a PKCE S256 authorization URL without prompt=consent by default" do
      result = oauth.authorization_url

      uri = URI.parse(result[:url])
      params = URI.decode_www_form(uri.query).to_h

      expect(uri.scheme).to eq("https")
      expect(uri.host).to eq("accounts.google.com")
      expect(uri.path).to eq("/o/oauth2/v2/auth")
      expect(params["client_id"]).to eq(client_id)
      expect(params["redirect_uri"]).to eq(redirect_uri)
      expect(params["response_type"]).to eq("code")
      expect(params["scope"]).to eq(required_scope)
      expect(params["access_type"]).to eq("offline")
      expect(params["include_granted_scopes"]).to eq("false")
      expect(params["code_challenge_method"]).to eq("S256")
      expect(params["state"]).to eq(result[:state])
      expect(params["nonce"]).to eq(result[:nonce])
      expect(params).not_to have_key("prompt")

      expected_challenge = Base64.urlsafe_encode64(
        Digest::SHA256.digest(result[:code_verifier]),
        padding: false
      )
      expect(params["code_challenge"]).to eq(expected_challenge)
    end

    it "includes prompt=consent only when reconsent: true" do
      result = oauth.authorization_url(reconsent: true)
      params = URI.decode_www_form(URI.parse(result[:url]).query).to_h

      expect(params["prompt"]).to eq("consent")
    end
  end

  describe "#exchange_code" do
    let(:token_response) do
      {
        access_token: "ya29.access",
        refresh_token: "1//refresh-secret",
        expires_in: 3600,
        scope: required_scope,
        id_token: build_id_token
      }
    end

    before do
      stub_token_response(body: token_response)
    end

    it "exchanges code, verifies ID token & allowlist, encrypts refresh token, and persists to repo" do
      result = exchange_code_with

      expect(result[:sub]).to eq("google-sub-1")
      expect(result[:email]).to eq("parent1@household.test")
      expect(result[:access_token]).to eq("ya29.access")
      expect(result[:refresh_token_present]).to be(true)

      expect(repo).to have_received(:upsert_oauth_token) do |args|
        expect(args[:sub]).to eq("google-sub-1")
        expect(args[:email]).to eq("parent1@household.test")
        expect(args).not_to have_key(:access_token)
        expect(args[:scope]).to eq(required_scope)
        expect(args[:encrypted_refresh_token]).to include(:ciphertext, :iv, :auth_tag, :key_version)
      end
    end

    it "rejects state mismatch before calling token endpoint" do
      expect { exchange_code_with(state: "wrong-state") }
        .to raise_error(SchoolBell::Auth::StateMismatchError)

      expect(WebMock).not_to have_requested(:post, token_url)
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises InsufficientScopeError when calendar.events scope is missing" do
      stub_token_response(body: token_response.merge(scope: "openid email profile"))
      revoke_stub = stub_revoke

      expect { exchange_code_with }
        .to raise_error(SchoolBell::Auth::InsufficientScopeError, /calendar\.events/)

      expect(revoke_stub).to have_been_requested.once
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises InvalidIdTokenError on nonce mismatch, revokes issued tokens, and does not touch Firestore" do
      stub_token_response(body: token_response.merge(id_token: build_id_token({ nonce: "other-nonce" })))
      revoke_stub = stub_revoke(with: { body: { token: "1//refresh-secret" } })

      expect { exchange_code_with }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /nonce/i)

      expect(revoke_stub).to have_been_requested.once
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises InvalidIdTokenError and revokes when the ID token has no usable sub" do
      stub_token_response(body: token_response.merge(id_token: build_id_token({ sub: nil })))
      revoke_stub = stub_revoke(with: { body: { token: "1//refresh-secret" } })

      expect { exchange_code_with }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /sub/)

      expect(revoke_stub).to have_been_requested.once
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises OAuthError when the token endpoint returns a non-Hash JSON body" do
      ["null", "[]", "123"].each do |body|
        stub_token_response(body: body)

        expect { exchange_code_with(code: "bad-code") }
          .to raise_error(SchoolBell::Auth::OAuthError, /unexpected/i)
      end

      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises OAuthError (not InvalidGrantError) when a non-200 token body is not a Hash" do
      stub_token_response(status: 400, body: "null")

      expect { exchange_code_with(code: "bad-code") }
        .to raise_error(SchoolBell::Auth::OAuthError, /unexpected/i)
    end

    it "raises OAuthError when a 200 token response has no usable access_token" do
      [{}, { "access_token" => "" }, { "access_token" => "   " }].each do |body|
        stub_token_response(body: body)

        expect { exchange_code_with(code: "bad-code") }
          .to raise_error(SchoolBell::Auth::OAuthError, /access_token/i)
      end

      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises UnauthorizedEmailError for non-allowlisted email, revokes token, and skips Firestore" do
      stub_token_response(body: token_response.merge(id_token: build_id_token({ email: "intruder@other.test" })))
      revoke_stub = stub_revoke(with: { body: { token: "1//refresh-secret" } })

      expect { exchange_code_with }
        .to raise_error(SchoolBell::Auth::UnauthorizedEmailError)

      expect(revoke_stub).to have_been_requested
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "checks ID token and allowlist before scope so unauthorized emails get UnauthorizedEmailError" do
      stub_token_response(body: token_response.merge(
        scope: "openid email profile",
        id_token: build_id_token({ email: "intruder@other.test" })
      ))
      revoke_stub = stub_revoke(with: { body: { token: "1//refresh-secret" } })

      expect { exchange_code_with }
        .to raise_error(SchoolBell::Auth::UnauthorizedEmailError)

      expect(revoke_stub).to have_been_requested
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises OAuthError when token endpoint returns non-200" do
      stub_token_response(status: 400, body: { error: "invalid_request" })

      expect { exchange_code_with(code: "bad-code") }
        .to raise_error(SchoolBell::Auth::OAuthError)
    end

    it "raises OAuthError when token endpoint returns invalid JSON" do
      stub_token_response(status: 502, body: "not-json")

      expect { exchange_code_with(code: "bad-code") }
        .to raise_error(SchoolBell::Auth::OAuthError, /invalid JSON/i)
    end

    it "works without repo/token_cipher configured and without expires_in" do
      stateless_oauth = described_class.new(
        client_id: client_id,
        client_secret: client_secret,
        redirect_uri: redirect_uri,
        allowlist_gate: allowlist_gate
      )
      stub_token_response(body: token_response.except(:expires_in))

      result = exchange_code_with(client: stateless_oauth)
      expect(result[:email]).to eq("parent1@household.test")
    end

    it "raises OAuthError on token endpoint Faraday transport errors" do
      stub_request(:post, token_url).to_raise(Faraday::TimeoutError.new("timeout"))

      expect { exchange_code_with }
        .to raise_error(SchoolBell::Auth::OAuthError, /failed/i)
    end
  end

  describe "#refresh_access_token" do
    let(:encrypted_refresh) { token_cipher.encrypt("1//stored-refresh", sub: "google-sub-1") }

    before do
      allow(repo).to receive(:get_oauth_token).with("google-sub-1").and_return(
        sub: "google-sub-1",
        email: "parent1@household.test",
        encrypted_refresh_token: encrypted_refresh
      )
    end

    it "decrypts stored refresh_token, refreshes access_token, and updates repo" do
      stub_token_response(
        body: { access_token: "ya29.refreshed", expires_in: 3600, scope: required_scope },
        body_match: hash_including(grant_type: "refresh_token", refresh_token: "1//stored-refresh")
      )

      result = oauth.refresh_access_token(sub: "google-sub-1")

      expect(result[:access_token]).to eq("ya29.refreshed")
      expect(result[:expires_in]).to eq(3600)
      expect(repo).to have_received(:upsert_oauth_token) do |args|
        expect(args[:sub]).to eq("google-sub-1")
        expect(args).not_to have_key(:access_token)
        expect(args[:encrypted_refresh_token]).to be_nil
      end
    end

    it "persists a rotated refresh_token when the refresh response includes one" do
      stub_token_response(
        body: { access_token: "ya29.refreshed", expires_in: 3600, scope: required_scope,
                refresh_token: "1//rotated" }
      )

      result = oauth.refresh_access_token(sub: "google-sub-1")

      expect(result[:access_token]).to eq("ya29.refreshed")
      expect(repo).to have_received(:upsert_oauth_token) do |args|
        expect(token_cipher.decrypt(args[:encrypted_refresh_token], sub: "google-sub-1")).to eq("1//rotated")
      end
    end

    it "still returns the refreshed access token when the metadata upsert fails" do
      allow(repo).to receive(:upsert_oauth_token)
        .and_raise(Google::Cloud::UnavailableError.new("transient"))
      stub_token_response(body: { access_token: "ya29.refreshed", expires_in: 3600, scope: required_scope })

      result = oauth.refresh_access_token(sub: "google-sub-1")

      expect(result[:access_token]).to eq("ya29.refreshed")
    end

    it "raises OAuthError when a refresh 200 response has no access_token and does not upsert" do
      expect(repo).not_to receive(:upsert_oauth_token)
      stub_token_response(body: { expires_in: 3600, scope: required_scope })

      expect { oauth.refresh_access_token(sub: "google-sub-1") }
        .to raise_error(SchoolBell::Auth::OAuthError, /access_token/i)
    end

    it "raises InsufficientScopeError before overwriting stored scope when refresh token grant loses calendar scope" do
      expect(repo).not_to receive(:upsert_oauth_token)
      stub_token_response(body: { access_token: "ya29.refreshed", expires_in: 3600, scope: "openid email profile" })

      expect { oauth.refresh_access_token(sub: "google-sub-1") }
        .to raise_error(SchoolBell::Auth::InsufficientScopeError, /calendar\.events/)
    end

    it "allows refresh responses that omit scope (RFC-safe)" do
      stub_token_response(body: { access_token: "ya29.refreshed", expires_in: 3600 })

      result = oauth.refresh_access_token(sub: "google-sub-1")
      expect(result[:access_token]).to eq("ya29.refreshed")
    end

    it "raises InvalidGrantError when Google returns invalid_grant" do
      stub_token_response(status: 400, body: { error: "invalid_grant", error_description: "Token has been revoked" })

      expect { oauth.refresh_access_token(sub: "google-sub-1") }
        .to raise_error(SchoolBell::Auth::InvalidGrantError, /invalid_grant/i)
    end

    it "raises OAuthError on other HTTP errors during refresh" do
      stub_token_response(status: 500, body: { error: "server_error" })

      expect { oauth.refresh_access_token(sub: "google-sub-1") }
        .to raise_error(SchoolBell::Auth::OAuthError)
    end
  end

  describe "#revoke" do
    it "posts to Google revoke endpoint with form Content-Type and returns true on 200" do
      stub_revoke(with: {
                    body: { token: "1//token-to-revoke" },
                    headers: { "Content-Type" => "application/x-www-form-urlencoded" }
                  })

      expect(oauth.revoke("1//token-to-revoke")).to be(true)
    end

    it "returns false on HTTP failure (best-effort)" do
      stub_revoke(status: 400)

      expect(oauth.revoke("bad-token")).to be(false)
    end

    it "returns false on network error (best-effort)" do
      stub_request(:post, revoke_url).to_raise(Faraday::ConnectionFailed.new("offline"))

      expect(oauth.revoke("bad-token")).to be(false)
    end

    it "returns false when token is nil or blank" do
      expect(oauth.revoke(nil)).to be(false)
      expect(oauth.revoke("  ")).to be(false)
    end
  end
end
