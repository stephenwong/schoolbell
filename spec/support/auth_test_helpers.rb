# frozen_string_literal: true

require "json"
require "jwt"
require "openssl"
require_relative "fake_firestore"
require_relative "../../lib/store/firestore_repo"

module AuthTestHelpers
  JSON_HEADERS = { "Content-Type" => "application/json" }.freeze
  JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs"
  TOKEN_URL = "https://oauth2.googleapis.com/token"
  REVOKE_URL = "https://oauth2.googleapis.com/revoke"

  # Independent test literals (never aliases of production constants, so a
  # production rename/drift fails these specs instead of following along).
  TEST_CLIENT_ID = "test-client-id.apps.googleusercontent.com"
  TEST_CLIENT_SECRET = "test-client-secret"
  TEST_SUB = "google-sub-1"
  TEST_EMAIL = "parent1@household.test"
  TEST_ALLOWED_EMAILS = %w[parent1@household.test parent2@household.test].freeze
  TEST_REQUIRED_SCOPE = "openid email profile https://www.googleapis.com/auth/calendar.events"
  TEST_ACCESS_TOKEN = "ya29.access"
  TEST_REFRESH_TOKEN = "1//refresh-secret"
  TEST_STORED_REFRESH_TOKEN = "1//stored-refresh"
  TEST_REFRESHED_ACCESS_TOKEN = "ya29.refreshed"
  TEST_ROTATED_REFRESH_TOKEN = "1//rotated"
  TEST_NONCE = "nonce-abc-123"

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

  def jwk_for(key, kid: "test-key-1")
    JWT::JWK.new(key, { use: "sig", alg: "RS256", kid: kid })
  end

  def jwk
    jwk_for(rsa_key)
  end

  def jwks_payload_for(key, kid: "test-key-1")
    { keys: [jwk_for(key, kid: kid).export] }.to_json
  end

  def jwks_payload
    jwks_payload_for(rsa_key)
  end

  def valid_nonce
    TEST_NONCE
  end

  def build_id_token(overrides = {}, key: rsa_key, kid: "test-key-1", client_id: TEST_CLIENT_ID)
    now = Time.now.to_i
    claims = {
      iss: "https://accounts.google.com",
      aud: client_id,
      sub: TEST_SUB,
      email: TEST_EMAIL,
      email_verified: true,
      nonce: valid_nonce,
      iat: now - 10,
      exp: now + 3600
    }.merge(overrides)
    JWT.encode(claims, key, "RS256", { kid: kid })
  end

  def stub_jwks(body: jwks_payload, status: 200, url: JWKS_URL, raise_error: nil)
    stub_http(:get, url, body: body, status: status, headers: JSON_HEADERS, raise_error: raise_error)
  end

  def stub_token_response(body: nil, status: 200, url: TOKEN_URL, body_match: nil, raise_error: nil)
    serialized = body.is_a?(String) ? body : body.to_json
    stub_http(:post, url, body: serialized, status: status, headers: JSON_HEADERS,
                          with: body_match ? { body: body_match } : nil, raise_error: raise_error)
  end

  def stub_revoke(status: 200, body: "", url: REVOKE_URL, with: nil, raise_error: nil)
    stub_http(:post, url, body: body, status: status, with: with, raise_error: raise_error)
  end

  def stub_jwks_sequence(*bodies, url: JWKS_URL)
    stub = stub_request(:get, url).to_return(status: 200, body: bodies.first, headers: JSON_HEADERS)
    bodies.drop(1).each do |body|
      stub = stub.then.to_return(status: 200, body: body, headers: JSON_HEADERS)
    end
    stub
  end

  def capture_oauth_upsert(repo)
    captured = {}
    allow(repo).to receive(:upsert_oauth_token) do |**args|
      expect(args).not_to have_key(:access_token)
      captured.replace(args)
      {}
    end
    captured
  end

  # Pass the cipher instance the SUT decrypts with: build_token_cipher mints
  # a fresh key per call, so minting one here would be undecryptable.
  def stub_stored_refresh_token(repo, cipher:, sub:, email:)
    encrypted = cipher.encrypt(TEST_STORED_REFRESH_TOKEN, sub: sub)
    allow(repo).to receive(:get_oauth_token).with(sub).and_return(
      sub: sub, email: email, encrypted_refresh_token: encrypted
    )
  end

  def build_token_cipher(key: OpenSSL::Random.random_bytes(32), key_version: 1)
    SchoolBell::Auth::TokenCipher.new(key: key, key_version: key_version)
  end

  # A real store in memory: a double would accept fields that the store refuses.
  def build_oauth_repo_double
    repo = SchoolBell::Store::FirestoreRepo.new(client: FakeFirestore::Client.new({}), prefix: "test_")
    allow(repo).to receive(:upsert_oauth_token).and_call_original
    repo
  end

  private

  # rubocop:disable-next Metrics/ParameterLists
  def stub_http(method, url, body:, status: 200, headers: nil, with: nil, raise_error: nil)
    request = stub_request(method, url)
    request = request.with(with) if with
    return request.to_raise(raise_error) if raise_error

    if headers
      request.to_return(status: status, body: body, headers: headers)
    else
      request.to_return(status: status, body: body)
    end
  end
end # rubocop:enable Metrics/ModuleLength
