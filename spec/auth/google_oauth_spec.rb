# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/auth/token_cipher"
require_relative "../../lib/auth/allowlist_gate"
require_relative "../../lib/auth/google_oauth"
require_relative "../support/auth_test_helpers"

RSpec.describe SchoolBell::Auth::GoogleOAuth do
  let(:client_id) { AuthTestHelpers::TEST_CLIENT_ID }
  let(:client_secret) { AuthTestHelpers::TEST_CLIENT_SECRET }
  let(:redirect_uri) { "https://schoolbell.example.test/auth/callback" }
  let(:allowlist_gate) { SchoolBell::Auth::AllowlistGate.new(AuthTestHelpers::TEST_ALLOWED_EMAILS) }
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

  let(:valid_state) { "state-xyz-789" }
  let(:code_verifier) { "verifier-1234567890" }
  let(:required_scope) { AuthTestHelpers::TEST_REQUIRED_SCOPE }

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

  def auth_params(result)
    URI.decode_www_form(URI.parse(result[:url]).query).to_h
  end

  describe "#authorization_url" do
    it "builds an authorization URL with the required OAuth params" do
      result = oauth.authorization_url

      uri = URI.parse(result[:url])
      params = auth_params(result)

      expect(uri.scheme).to eq("https")
      expect(uri.host).to eq("accounts.google.com")
      expect(uri.path).to eq("/o/oauth2/v2/auth")
      expect(params["client_id"]).to eq(client_id)
      expect(params["redirect_uri"]).to eq(redirect_uri)
      expect(params["response_type"]).to eq("code")
      expect(params["scope"]).to eq(required_scope)
      expect(params["access_type"]).to eq("offline")
      expect(params["include_granted_scopes"]).to eq("false")
      expect(params["state"]).to eq(result[:state])
      expect(params["nonce"]).to eq(result[:nonce])
    end

    it "uses a PKCE S256 code_challenge derived from the code_verifier" do
      result = oauth.authorization_url
      params = auth_params(result)

      expect(params["code_challenge_method"]).to eq("S256")

      expected_challenge = Base64.urlsafe_encode64(
        Digest::SHA256.digest(result[:code_verifier]),
        padding: false
      )
      expect(params["code_challenge"]).to eq(expected_challenge)
    end

    [[false, nil], [true, "consent"]].each do |reconsent, expected_prompt|
      it "sets prompt to #{expected_prompt.inspect} when reconsent: #{reconsent}" do
        result = oauth.authorization_url(reconsent: reconsent)
        params = auth_params(result)

        if expected_prompt
          expect(params["prompt"]).to eq(expected_prompt)
        else
          expect(params).not_to have_key("prompt")
        end
      end
    end
  end

  describe "#exchange_code" do
    let(:token_response) do
      {
        access_token: AuthTestHelpers::TEST_ACCESS_TOKEN,
        refresh_token: AuthTestHelpers::TEST_REFRESH_TOKEN,
        expires_in: 3600,
        scope: required_scope,
        id_token: build_id_token
      }
    end

    def stub_failed_exchange(overrides, error:, revoke_with: nil, message: nil)
      stub_token_response(body: token_response.merge(overrides))
      revoke_stub = revoke_with ? stub_revoke(with: revoke_with) : stub_revoke

      if message
        expect { exchange_code_with }.to raise_error(error, message)
      else
        expect { exchange_code_with }.to raise_error(error)
      end

      expect(revoke_stub).to have_been_requested.once
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    before do
      stub_jwks
      stub_token_response(body: token_response)
    end

    it "exchanges code, verifies ID token & allowlist, encrypts refresh token, and persists to repo" do
      upsert_args = capture_oauth_upsert(repo)
      result = exchange_code_with

      expect(result[:sub]).to eq(AuthTestHelpers::TEST_SUB)
      expect(result[:email]).to eq(AuthTestHelpers::TEST_EMAIL)
      expect(result[:access_token]).to eq(AuthTestHelpers::TEST_ACCESS_TOKEN)
      expect(result[:refresh_token_present]).to be(true)

      expect(upsert_args[:sub]).to eq(AuthTestHelpers::TEST_SUB)
      expect(upsert_args[:email]).to eq(AuthTestHelpers::TEST_EMAIL)
      expect(upsert_args[:scope]).to eq(required_scope)
      expect(upsert_args[:encrypted_refresh_token]).to include(:ciphertext, :iv, :auth_tag, :key_version)
    end

    it "treats a whitespace-only refresh_token as absent on exchange" do
      stub_token_response(body: token_response.merge(refresh_token: "   "))

      result = exchange_code_with

      expect(result[:refresh_token_present]).to be(false)
      expect(repo).to have_received(:upsert_oauth_token)
        .with(hash_including(encrypted_refresh_token: nil))
    end

    it "rejects state mismatch before calling token endpoint" do
      expect { exchange_code_with(state: "wrong-state") }
        .to raise_error(SchoolBell::Auth::StateMismatchError)

      expect(WebMock).not_to have_requested(:post, AuthTestHelpers::TOKEN_URL)
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "raises InsufficientScopeError when calendar.events scope is missing" do
      stub_failed_exchange({ scope: "openid email profile" },
                           error: SchoolBell::Auth::InsufficientScopeError, message: /calendar\.events/)
    end

    it "forgets the saved token when a parent leaves out the calendar, but only once Google has cut it off" do
      kept = [200, 503].map do |status|
        repo.upsert_oauth_token(sub: "sub-parent-1", email: "parent1@household.test", expires_at: nil,
                                encrypted_refresh_token: "saved", scope: AuthTestHelpers::TEST_REQUIRED_SCOPE)
        stub_token_response(body: token_response.merge(scope: "openid email profile",
                                                       id_token: build_id_token({ sub: "sub-parent-1" })))
        stub_revoke(status: status)
        expect { exchange_code_with }.to raise_error(SchoolBell::Auth::InsufficientScopeError)
        repo.get_oauth_token("sub-parent-1")&.fetch(:encrypted_refresh_token)
      end
      expect(kept).to eq([nil, "saved"])

      stub_revoke
      allow(repo).to receive(:delete_oauth_token).and_raise(SchoolBell::Store::FirestoreRestClient::Error, "down")
      expect { exchange_code_with }.to raise_error(SchoolBell::Auth::InsufficientScopeError)
    end

    it "raises InvalidIdTokenError on nonce mismatch, revokes issued tokens, and does not touch Firestore" do
      stub_failed_exchange({ id_token: build_id_token({ nonce: "other-nonce" }) },
                           revoke_with: { body: { token: AuthTestHelpers::TEST_REFRESH_TOKEN } },
                           error: SchoolBell::Auth::InvalidIdTokenError, message: /nonce/i)
    end

    it "raises InvalidIdTokenError and revokes when the ID token has no usable sub" do
      stub_failed_exchange({ id_token: build_id_token({ sub: nil }) },
                           revoke_with: { body: { token: AuthTestHelpers::TEST_REFRESH_TOKEN } },
                           error: SchoolBell::Auth::InvalidIdTokenError, message: /sub/)
    end

    { "answers with an error" => { status: 503 }, "sends something else" => { body: "not-json" },
      "can't be reached" => { raise_error: Faraday::ConnectionFailed.new("offline") } }.each do |problem, answer|
      it "doesn't cut off the parent's other devices when Google's key server #{problem}" do
        stub_token_response(body: token_response)
        stub_jwks(**answer)
        revoke = stub_revoke

        expect { exchange_code_with }.to raise_error(SchoolBell::Auth::InvalidIdTokenError)
        expect(revoke).not_to have_been_requested
      end
    end

    ["null", "[]", "123"].each do |body|
      it "raises OAuthError when the token endpoint returns a non-Hash JSON body (#{body})" do
        stub_token_response(body: body)

        expect { exchange_code_with(code: "bad-code") }
          .to raise_error(SchoolBell::Auth::OAuthError, /unexpected/i)

        expect(repo).not_to have_received(:upsert_oauth_token)
      end
    end

    it "raises OAuthError (not InvalidGrantError) when a non-200 token body is not a Hash" do
      stub_token_response(status: 400, body: "null")

      expect { exchange_code_with(code: "bad-code") }
        .to raise_error(SchoolBell::Auth::OAuthError, /unexpected/i)
    end

    [{}, { "access_token" => "" }, { "access_token" => "   " }].each do |body|
      it "raises OAuthError when a 200 token response has no usable access_token (#{body.inspect})" do
        stub_token_response(body: body)

        expect { exchange_code_with(code: "bad-code") }
          .to raise_error(SchoolBell::Auth::OAuthError, /access_token/i)

        expect(repo).not_to have_received(:upsert_oauth_token)
      end
    end

    it "raises UnauthorizedEmailError for non-allowlisted email, revokes token, and skips Firestore" do
      stub_failed_exchange({ id_token: build_id_token({ email: "intruder@other.test" }) },
                           revoke_with: { body: { token: AuthTestHelpers::TEST_REFRESH_TOKEN } },
                           error: SchoolBell::Auth::UnauthorizedEmailError)
    end

    it "checks ID token and allowlist before scope so unauthorized emails get UnauthorizedEmailError" do
      stub_failed_exchange(
        {
          scope: "openid email profile",
          id_token: build_id_token({ email: "intruder@other.test" })
        },
        revoke_with: { body: { token: AuthTestHelpers::TEST_REFRESH_TOKEN } },
        error: SchoolBell::Auth::UnauthorizedEmailError
      )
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
      expect(result[:email]).to eq(AuthTestHelpers::TEST_EMAIL)
    end

    it "raises OAuthError on token endpoint Faraday transport errors" do
      stub_token_response(url: AuthTestHelpers::TOKEN_URL,
                          raise_error: Faraday::TimeoutError.new("timeout"))

      expect { exchange_code_with }
        .to raise_error(SchoolBell::Auth::OAuthError, /failed/i)
    end
  end

  describe "#refresh_access_token" do
    let(:refresh_response) do
      { access_token: AuthTestHelpers::TEST_REFRESHED_ACCESS_TOKEN, expires_in: 3600, scope: required_scope }
    end

    before do
      stub_stored_refresh_token(repo, cipher: token_cipher,
                                      sub: AuthTestHelpers::TEST_SUB, email: AuthTestHelpers::TEST_EMAIL)
    end

    it "decrypts stored refresh_token, refreshes access_token, and updates repo" do
      upsert_args = capture_oauth_upsert(repo)
      stub_token_response(
        body: refresh_response,
        body_match: hash_including(grant_type: "refresh_token",
                                   refresh_token: AuthTestHelpers::TEST_STORED_REFRESH_TOKEN)
      )

      result = oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB)

      expect(result[:access_token]).to eq(AuthTestHelpers::TEST_REFRESHED_ACCESS_TOKEN)
      expect(result[:expires_in]).to eq(3600)
      expect(upsert_args[:sub]).to eq(AuthTestHelpers::TEST_SUB)
      expect(upsert_args[:encrypted_refresh_token]).to be_nil
    end

    it "persists a rotated refresh_token when the refresh response includes one" do
      upsert_args = capture_oauth_upsert(repo)
      stub_token_response(body: refresh_response.merge(refresh_token: AuthTestHelpers::TEST_ROTATED_REFRESH_TOKEN))

      result = oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB)

      expect(result[:access_token]).to eq(AuthTestHelpers::TEST_REFRESHED_ACCESS_TOKEN)
      expect(token_cipher.decrypt(upsert_args[:encrypted_refresh_token],
                                  sub: AuthTestHelpers::TEST_SUB)).to eq(AuthTestHelpers::TEST_ROTATED_REFRESH_TOKEN)
    end

    it "still returns the refreshed access token when the metadata upsert fails" do
      allow(repo).to receive(:upsert_oauth_token)
        .and_raise(SchoolBell::Store::FirestoreRestClient::Error.new("transient", status_code: 503))
      stub_token_response(body: refresh_response)

      result = oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB)

      expect(result[:access_token]).to eq(AuthTestHelpers::TEST_REFRESHED_ACCESS_TOKEN)
    end

    it "raises OAuthError when a refresh 200 response has no access_token and does not upsert" do
      expect(repo).not_to receive(:upsert_oauth_token)
      stub_token_response(body: refresh_response.except(:access_token))

      expect { oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB) }
        .to raise_error(SchoolBell::Auth::OAuthError, /access_token/i)
    end

    it "raises InsufficientScopeError before overwriting stored scope when refresh token grant loses calendar scope" do
      expect(repo).not_to receive(:upsert_oauth_token)
      stub_token_response(body: refresh_response.merge(scope: "openid email profile"))

      expect { oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB) }
        .to raise_error(SchoolBell::Auth::InsufficientScopeError, /calendar\.events/)
    end

    it "allows refresh responses that omit scope (RFC-safe)" do
      stub_token_response(body: refresh_response.except(:scope))

      result = oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB)
      expect(result[:access_token]).to eq(AuthTestHelpers::TEST_REFRESHED_ACCESS_TOKEN)
    end

    it "raises InvalidGrantError when Google returns invalid_grant" do
      stub_token_response(status: 400, body: { error: "invalid_grant", error_description: "Token has been revoked" })

      expect { oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB) }
        .to raise_error(SchoolBell::Auth::InvalidGrantError, /invalid_grant/i)
    end

    it "raises OAuthError on other HTTP errors during refresh" do
      stub_token_response(status: 500, body: { error: "server_error" })

      expect { oauth.refresh_access_token(sub: AuthTestHelpers::TEST_SUB) }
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
      stub_revoke(url: AuthTestHelpers::REVOKE_URL, raise_error: Faraday::ConnectionFailed.new("offline"))

      expect(oauth.revoke("bad-token")).to be(false)
    end

    it "returns false when token is nil or blank" do
      expect(oauth.revoke(nil)).to be(false)
      expect(oauth.revoke("  ")).to be(false)
    end
  end
end
