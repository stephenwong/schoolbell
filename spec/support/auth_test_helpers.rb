# frozen_string_literal: true

require "json"
require "jwt"
require "openssl"

module AuthTestHelpers
  JSON_HEADERS = { "Content-Type" => "application/json" }.freeze
  JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs"
  TOKEN_URL = "https://oauth2.googleapis.com/token"
  REVOKE_URL = "https://oauth2.googleapis.com/revoke"

  def self.rsa_key
    @rsa_key ||= OpenSSL::PKey::RSA.generate(2048)
  end

  def self.other_rsa_key
    @other_rsa_key ||= OpenSSL::PKey::RSA.generate(2048)
  end

  def rsa_key
    AuthTestHelpers.rsa_key
  end

  def other_rsa_key
    AuthTestHelpers.other_rsa_key
  end

  def jwk
    JWT::JWK.new(rsa_key, { use: "sig", alg: "RS256", kid: "test-key-1" })
  end

  def jwks_payload
    { keys: [jwk.export] }.to_json
  end

  def valid_nonce
    "nonce-abc-123"
  end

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

  def stub_jwks(body: jwks_payload, status: 200, url: JWKS_URL)
    stub_request(:get, url).to_return(status: status, body: body, headers: JSON_HEADERS)
  end

  def stub_token_response(body:, status: 200, url: TOKEN_URL, body_match: nil)
    request = stub_request(:post, url)
    request = request.with(body: body_match) if body_match
    request.to_return(status: status, body: body.is_a?(String) ? body : body.to_json, headers: JSON_HEADERS)
  end

  def stub_revoke(status: 200, body: "", url: REVOKE_URL, with: nil)
    request = stub_request(:post, url)
    request = request.with(with) if with
    request.to_return(status: status, body: body)
  end

  def build_token_cipher(key: OpenSSL::Random.random_bytes(32), key_version: 1)
    SchoolBell::Auth::TokenCipher.new(key: key, key_version: key_version)
  end

  def build_oauth_repo_double
    instance_double("FirestoreRepo", upsert_oauth_token: {}, get_oauth_token: nil)
  end
end
