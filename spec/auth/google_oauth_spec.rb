# frozen_string_literal: true

require "spec_helper"
require "jwt"
require "openssl"
require_relative "../../lib/auth/token_cipher"
require_relative "../../lib/auth/allowlist_gate"
require_relative "../../lib/auth/google_oauth"

RSpec.describe SchoolBell::Auth::GoogleOAuth do
  let(:client_id) { "test-client-id.apps.googleusercontent.com" }
  let(:client_secret) { "test-client-secret" }
  let(:redirect_uri) { "https://schoolbell.example.test/auth/callback" }
  let(:allowlist_gate) { SchoolBell::Auth::AllowlistGate.new(%w[parent1@household.test parent2@household.test]) }
  let(:token_cipher) { SchoolBell::Auth::TokenCipher.new(key: OpenSSL::Random.random_bytes(32)) }
  let(:repo) { instance_double("FirestoreRepo", upsert_oauth_token: {}, get_oauth_token: nil) }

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

  let(:rsa_key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:jwk) { JWT::JWK.new(rsa_key, { use: "sig", alg: "RS256", kid: "test-key-1" }) }
  let(:jwks_payload) { { keys: [jwk.export] }.to_json }

  let(:valid_nonce) { "nonce-abc-123" }
  let(:valid_state) { "state-xyz-789" }
  let(:code_verifier) { "verifier-1234567890" }
  let(:required_scope) { "openid email profile https://www.googleapis.com/auth/calendar.events" }

  def build_id_token(overrides = {}, key: rsa_key, kid: "test-key-1")
    now = Time.now.to_i
    claims = {
      iss: "https://accounts.google.com",
      aud: client_id,
      sub: "google-sub-1",
      email: "parent1@household.test",
      email_verified: true,
      nonce: valid_nonce,
      iat: now - 10,
      exp: now + 3600
    }.merge(overrides)
    JWT.encode(claims, key, "RS256", { kid: kid })
  end

  before do
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs")
      .to_return(status: 200, body: jwks_payload, headers: { "Content-Type" => "application/json" })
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
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 200, body: token_response.to_json, headers: { "Content-Type" => "application/json" })
    end

    it "exchanges code, verifies ID token & allowlist, encrypts refresh token, and persists to repo" do
      result = oauth.exchange_code(
        code: "auth-code-1",
        state: valid_state,
        expected_state: valid_state,
        expected_nonce: valid_nonce,
        code_verifier: code_verifier
      )

      expect(result[:sub]).to eq("google-sub-1")
      expect(result[:email]).to eq("parent1@household.test")
      expect(result[:access_token]).to eq("ya29.access")
      expect(result[:refresh_token_present]).to be(true)

      expect(repo).to have_received(:upsert_oauth_token).with(
        hash_including(
          sub: "google-sub-1",
          email: "parent1@household.test",
          access_token: "ya29.access",
          scope: required_scope,
          encrypted_refresh_token: hash_including(:ciphertext, :iv, :auth_tag, :key_version)
        )
      )
    end

    it "rejects state mismatch before calling token endpoint" do
      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: "wrong-state",
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::StateMismatchError)

      expect(WebMock).not_to have_requested(:post, "https://oauth2.googleapis.com/token")
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises InsufficientScopeError when calendar.events scope is missing" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(
          status: 200,
          body: token_response.merge(scope: "openid email profile").to_json,
          headers: { "Content-Type" => "application/json" }
        )

      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::InsufficientScopeError, /calendar\.events/)

      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises InvalidIdTokenError on nonce mismatch and does not touch Firestore" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(
          status: 200,
          body: token_response.merge(id_token: build_id_token({ nonce: "other-nonce" })).to_json,
          headers: { "Content-Type" => "application/json" }
        )

      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::InvalidIdTokenError, /nonce/i)

      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises InvalidIdTokenError on expired or invalid signature ID token and does not touch Firestore" do
      other_key = OpenSSL::PKey::RSA.generate(2048)
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(
          status: 200,
          body: token_response.merge(id_token: build_id_token({}, key: other_key)).to_json,
          headers: { "Content-Type" => "application/json" }
        )

      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::InvalidIdTokenError)

      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises UnauthorizedEmailError for non-allowlisted email BEFORE touching Firestore" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(
          status: 200,
          body: token_response.merge(id_token: build_id_token({ email: "intruder@other.test" })).to_json,
          headers: { "Content-Type" => "application/json" }
        )

      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::UnauthorizedEmailError)

      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises OAuthError when token endpoint returns non-200 or invalid JSON" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 400, body: { error: "invalid_request" }.to_json)

      expect do
        oauth.exchange_code(
          code: "bad-code",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::OAuthError)

      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 502, body: "not-json")

      expect do
        oauth.exchange_code(
          code: "bad-code",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::OAuthError, /invalid JSON/i)
    end

    it "raises InvalidIdTokenError when id_token is missing or JWKS fails" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 200, body: token_response.except(:id_token).to_json)

      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Missing id_token/)

      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 200, body: token_response.to_json)
      stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_return(status: 503, body: "")

      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::InvalidIdTokenError, /JWKS/)

      stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_return(status: 200, body: "not-json")
      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Invalid Google JWKS/)
    end

    it "works without repo/token_cipher configured and without expires_in" do
      stateless_oauth = described_class.new(
        client_id: client_id,
        client_secret: client_secret,
        redirect_uri: redirect_uri,
        allowlist_gate: allowlist_gate
      )
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 200, body: token_response.except(:expires_in).to_json)

      result = stateless_oauth.exchange_code(
        code: "auth-code-1",
        state: valid_state,
        expected_state: valid_state,
        expected_nonce: valid_nonce,
        code_verifier: code_verifier
      )
      expect(result[:email]).to eq("parent1@household.test")
    end

    it "passes nil encrypted_refresh_token when Google omits or returns blank refresh_token" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(
          status: 200,
          body: token_response.merge(refresh_token: "").to_json,
          headers: { "Content-Type" => "application/json" }
        )

      result = oauth.exchange_code(
        code: "auth-code-1",
        state: valid_state,
        expected_state: valid_state,
        expected_nonce: valid_nonce,
        code_verifier: code_verifier
      )

      expect(result[:refresh_token_present]).to be(false)
      expect(repo).to have_received(:upsert_oauth_token).with(
        hash_including(encrypted_refresh_token: nil)
      )
    end

    it "raises OAuthError / InvalidIdTokenError on Faraday transport errors" do
      stub_request(:post, "https://oauth2.googleapis.com/token").to_raise(Faraday::TimeoutError.new("timeout"))
      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::OAuthError, /failed/i)

      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 200, body: token_response.to_json)
      stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_raise(Faraday::ConnectionFailed.new("offline"))
      expect do
        oauth.exchange_code(
          code: "auth-code-1",
          state: valid_state,
          expected_state: valid_state,
          expected_nonce: valid_nonce,
          code_verifier: code_verifier
        )
      end.to raise_error(SchoolBell::Auth::InvalidIdTokenError, /JWKS/i)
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
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .with(body: hash_including(grant_type: "refresh_token", refresh_token: "1//stored-refresh"))
        .to_return(
          status: 200,
          body: { access_token: "ya29.refreshed", expires_in: 3600, scope: required_scope }.to_json,
          headers: { "Content-Type" => "application/json" }
        )

      result = oauth.refresh_access_token(sub: "google-sub-1")

      expect(result[:access_token]).to eq("ya29.refreshed")
      expect(result[:expires_in]).to eq(3600)
      expect(repo).to have_received(:upsert_oauth_token).with(
        hash_including(sub: "google-sub-1", access_token: "ya29.refreshed", encrypted_refresh_token: nil)
      )
    end

    it "raises InvalidGrantError when Google returns invalid_grant" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 400, body: { error: "invalid_grant", error_description: "Token has been revoked" }.to_json)

      expect { oauth.refresh_access_token(sub: "google-sub-1") }
        .to raise_error(SchoolBell::Auth::InvalidGrantError, /invalid_grant/i)
    end

    it "raises OAuthError when no stored refresh token exists" do
      allow(repo).to receive(:get_oauth_token).with("missing-sub").and_return(nil)

      expect { oauth.refresh_access_token(sub: "missing-sub") }
        .to raise_error(SchoolBell::Auth::OAuthError, /refresh token/i)
    end

    it "raises OAuthError on other HTTP errors during refresh" do
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 500, body: { error: "server_error" }.to_json)

      expect { oauth.refresh_access_token(sub: "google-sub-1") }
        .to raise_error(SchoolBell::Auth::OAuthError)
    end
  end

  describe "#revoke" do
    it "posts to Google revoke endpoint with form Content-Type and returns true on 200" do
      stub_request(:post, "https://oauth2.googleapis.com/revoke")
        .with(
          body: { token: "1//token-to-revoke" },
          headers: { "Content-Type" => "application/x-www-form-urlencoded" }
        )
        .to_return(status: 200, body: "")

      expect(oauth.revoke("1//token-to-revoke")).to be(true)
    end

    it "returns false on HTTP failure or network error (best-effort)" do
      stub_request(:post, "https://oauth2.googleapis.com/revoke").to_return(status: 400, body: "")
      expect(oauth.revoke("bad-token")).to be(false)

      stub_request(:post, "https://oauth2.googleapis.com/revoke").to_raise(Faraday::ConnectionFailed.new("offline"))
      expect(oauth.revoke("bad-token")).to be(false)
    end

    it "returns false when token is nil or blank" do
      expect(oauth.revoke(nil)).to be(false)
      expect(oauth.revoke("  ")).to be(false)
    end
  end
end
