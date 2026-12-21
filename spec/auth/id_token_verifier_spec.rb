# frozen_string_literal: true

require "spec_helper"
require "jwt"
require "openssl"
require "faraday"
require_relative "../../lib/auth/google_oauth"
require_relative "../../lib/auth/id_token_verifier"

RSpec.describe SchoolBell::Auth::IdTokenVerifier do
  let(:client_id) { "test-client-id.apps.googleusercontent.com" }
  let(:http_client) { Faraday.new { |f| f.options.timeout = 5 } }
  let(:verifier) { described_class.new(client_id: client_id, http_client: http_client) }
  let(:jwks_url) { described_class::JWKS_ENDPOINT }
  let(:valid_nonce) { "nonce-abc-123" }

  before(:context) do
    @rsa_key = OpenSSL::PKey::RSA.generate(2048)
    @other_rsa_key = OpenSSL::PKey::RSA.generate(2048)
  end

  let(:rsa_key) { @rsa_key }
  let(:other_rsa_key) { @other_rsa_key }
  let(:jwk) { JWT::JWK.new(rsa_key, { use: "sig", alg: "RS256", kid: "test-key-1" }) }
  let(:jwks_payload) { { keys: [jwk.export] }.to_json }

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
    stub_request(:get, jwks_url)
      .to_return(status: 200, body: jwks_payload, headers: { "Content-Type" => "application/json" })
  end

  describe "#verify!" do
    it "returns decoded claims for a valid RS256 ID token" do
      claims = verifier.verify!(build_id_token, expected_nonce: valid_nonce)

      expect(claims["sub"]).to eq("google-sub-1")
      expect(claims["email"]).to eq("parent1@household.test")
      expect(claims["email_verified"]).to be(true)
    end

    it "accepts both Google issuer variants" do
      claims = verifier.verify!(build_id_token({ iss: "accounts.google.com" }), expected_nonce: valid_nonce)

      expect(claims["iss"]).to eq("accounts.google.com")
    end

    it "raises InvalidIdTokenError when id_token is nil or empty" do
      expect { verifier.verify!(nil, expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Missing id_token/)
      expect { verifier.verify!("", expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Missing id_token/)
    end

    it "raises InvalidIdTokenError on nonce mismatch or empty nonce" do
      expect { verifier.verify!(build_id_token({ nonce: "wrong-nonce" }), expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /nonce mismatch/i)
      expect { verifier.verify!(build_id_token({ nonce: "" }), expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /nonce mismatch/i)
      expect { verifier.verify!(build_id_token, expected_nonce: "") }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /nonce mismatch/i)
    end

    it "raises InvalidIdTokenError on wrong signing key" do
      expect { verifier.verify!(build_id_token({}, key: other_rsa_key), expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    it "raises InvalidIdTokenError on expired token" do
      expect { verifier.verify!(build_id_token({ exp: Time.now.to_i - 60 }), expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    it "raises InvalidIdTokenError on wrong audience" do
      expect { verifier.verify!(build_id_token({ aud: "other-client-id" }), expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    it "raises InvalidIdTokenError when JWKS endpoint returns non-200" do
      stub_request(:get, jwks_url).to_return(status: 503, body: "")

      expect { verifier.verify!(build_id_token, expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Failed to fetch Google JWKS/)
    end

    it "raises InvalidIdTokenError when JWKS endpoint raises Faraday error" do
      stub_request(:get, jwks_url).to_raise(Faraday::ConnectionFailed.new("offline"))

      expect { verifier.verify!(build_id_token, expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Failed to fetch Google JWKS: Faraday::ConnectionFailed/)
    end

    it "raises InvalidIdTokenError when JWKS endpoint returns invalid JSON" do
      stub_request(:get, jwks_url).to_return(status: 200, body: "not-json")

      expect { verifier.verify!(build_id_token, expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Invalid Google JWKS JSON/)
    end

    it "caches JWKS across calls within the TTL" do
      verifier.verify!(build_id_token, expected_nonce: valid_nonce)
      verifier.verify!(build_id_token, expected_nonce: valid_nonce)

      expect(a_request(:get, jwks_url)).to have_been_made.once
    end

    it "does not force a JWKS refresh for an expired token with a valid signature" do
      verifier.verify!(build_id_token, expected_nonce: valid_nonce)

      expect { verifier.verify!(build_id_token({ exp: Time.now.to_i - 60 }), expected_nonce: valid_nonce) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /expired/i)
      expect(a_request(:get, jwks_url)).to have_been_made.once
    end

    it "refreshes JWKS once when verification fails with a signature/key error" do
      rotated_jwk = JWT::JWK.new(other_rsa_key, { use: "sig", alg: "RS256", kid: "test-key-2" })
      rotated_payload = { keys: [rotated_jwk.export] }.to_json

      stub_request(:get, jwks_url)
        .to_return(status: 200, body: jwks_payload, headers: { "Content-Type" => "application/json" })
        .then
        .to_return(status: 200, body: rotated_payload, headers: { "Content-Type" => "application/json" })

      # Prime cache with original key
      verifier.verify!(build_id_token, expected_nonce: valid_nonce)

      # Verify token signed with rotated key triggers a single refresh
      claims = verifier.verify!(build_id_token({}, key: other_rsa_key, kid: "test-key-2"),
                                expected_nonce: valid_nonce)
      expect(claims["sub"]).to eq("google-sub-1")
      expect(a_request(:get, jwks_url)).to have_been_made.twice
    end
  end
end
