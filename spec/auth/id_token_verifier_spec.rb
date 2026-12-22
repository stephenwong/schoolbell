# frozen_string_literal: true

require "spec_helper"
require "jwt"
require "openssl"
require "faraday"
require_relative "../../lib/auth/errors"
require_relative "../../lib/auth/id_token_verifier"
require_relative "../support/auth_test_helpers"

RSpec.describe SchoolBell::Auth::IdTokenVerifier do
  let(:client_id) { AuthTestHelpers::TEST_CLIENT_ID }
  let(:http_client) { Faraday.new { |f| f.options.timeout = 5 } }
  let(:verifier) { described_class.new(client_id: client_id, http_client: http_client) }
  include AuthTestHelpers

  let(:jwks_url) { AuthTestHelpers::JWKS_URL }

  def verify_token!(token, expected_nonce: valid_nonce)
    verifier.verify!(token, expected_nonce: expected_nonce)
  end

  before do
    stub_jwks(url: jwks_url)
  end

  describe "#verify!" do
    it "returns decoded claims for a valid RS256 ID token" do
      claims = verify_token!(build_id_token)

      expect(claims["sub"]).to eq(AuthTestHelpers::TEST_SUB)
      expect(claims["email"]).to eq(AuthTestHelpers::TEST_EMAIL)
      expect(claims["email_verified"]).to be(true)
    end

    it "accepts both Google issuer variants" do
      claims = verify_token!(build_id_token({ iss: "accounts.google.com" }))

      expect(claims["iss"]).to eq("accounts.google.com")
    end

    it "accepts an iat slightly ahead of the server clock (300s iat leeway)" do
      claims = verify_token!(build_id_token({ iat: Time.now.to_i + 120 }))

      expect(claims["sub"]).to eq(AuthTestHelpers::TEST_SUB)
    end

    it "still rejects an iat far ahead of the server clock" do
      expect { verify_token!(build_id_token({ iat: Time.now.to_i + 3600 })) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    [nil, "", "   ", 123_456].each do |bad_sub|
      it "raises InvalidIdTokenError when sub is #{bad_sub.inspect}" do
        expect { verify_token!(build_id_token({ sub: bad_sub })) }
          .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /sub/)
      end
    end

    it "raises InvalidIdTokenError when id_token is nil or empty" do
      expect { verify_token!(nil) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Missing id_token/)
      expect { verify_token!("") }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Missing id_token/)
    end

    ["wrong-nonce", ""].each do |bad_nonce|
      it "raises InvalidIdTokenError on nonce mismatch when token nonce is #{bad_nonce.inspect}" do
        expect { verify_token!(build_id_token({ nonce: bad_nonce })) }
          .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /nonce mismatch/i)
      end
    end

    it "raises InvalidIdTokenError on nonce mismatch when expected_nonce is empty" do
      expect { verify_token!(build_id_token, expected_nonce: "") }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /nonce mismatch/i)
    end

    it "raises InvalidIdTokenError on wrong signing key" do
      expect { verify_token!(build_id_token(key: other_rsa_key)) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    it "raises InvalidIdTokenError on expired token" do
      expect { verify_token!(build_id_token({ exp: Time.now.to_i - 60 })) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    it "raises InvalidIdTokenError on wrong audience" do
      expect { verify_token!(build_id_token({ aud: "other-client-id" })) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    it "raises InvalidIdTokenError when JWKS endpoint returns non-200" do
      stub_jwks(status: 503, body: "", url: jwks_url)

      expect { verify_token!(build_id_token) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Failed to fetch Google JWKS/)
    end

    it "raises InvalidIdTokenError when JWKS endpoint raises Faraday error" do
      stub_jwks(url: jwks_url, raise_error: Faraday::ConnectionFailed.new("offline"))

      expect { verify_token!(build_id_token) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Failed to fetch Google JWKS: Faraday::ConnectionFailed/)
    end

    it "raises InvalidIdTokenError when JWKS endpoint returns invalid JSON" do
      stub_jwks(body: "not-json", url: jwks_url)

      expect { verify_token!(build_id_token) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Invalid Google JWKS JSON/)
    end

    %w[123 null].each do |body|
      it "raises InvalidIdTokenError when JWKS endpoint returns a non-Hash JSON body (#{body})" do
        stub_jwks(body: body, url: jwks_url)

        expect { verify_token!(build_id_token) }
          .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Invalid Google JWKS/)
      end
    end

    %w[{"keys":123} {}].each do |body|
      it "raises InvalidIdTokenError and does not cache a Hash JWKS body without a keys array (#{body})" do
        stub_jwks_sequence(body, jwks_payload, url: jwks_url)

        expect { verify_token!(build_id_token) }
          .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Invalid Google JWKS/)

        claims = verify_token!(build_id_token)
        expect(claims["sub"]).to eq(AuthTestHelpers::TEST_SUB)
        expect(a_request(:get, jwks_url)).to have_been_made.twice
      end
    end

    it "does not cache a non-Hash JWKS body, so the next call refetches" do
      stub_jwks_sequence("123", jwks_payload, url: jwks_url)

      expect { verify_token!(build_id_token) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Invalid Google JWKS/)

      claims = verify_token!(build_id_token)
      expect(claims["sub"]).to eq(AuthTestHelpers::TEST_SUB)
      expect(a_request(:get, jwks_url)).to have_been_made.twice
    end

    it "caches JWKS across calls within the TTL" do
      verify_token!(build_id_token)
      verify_token!(build_id_token)

      expect(a_request(:get, jwks_url)).to have_been_made.once
    end

    it "does not force a JWKS refresh for an expired token with a valid signature" do
      verify_token!(build_id_token)

      expect { verify_token!(build_id_token({ exp: Time.now.to_i - 60 })) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /expired/i)
      expect(a_request(:get, jwks_url)).to have_been_made.once
    end

    it "refreshes JWKS once when verification fails with a signature/key error" do
      rotated_payload = jwks_payload_for(other_rsa_key, kid: "test-key-2")

      stub_jwks_sequence(jwks_payload, rotated_payload, url: jwks_url)

      # Prime cache with original key
      verify_token!(build_id_token)

      # Verify token signed with rotated key triggers a single refresh
      claims = verify_token!(build_id_token(key: other_rsa_key, kid: "test-key-2"))
      expect(claims["sub"]).to eq(AuthTestHelpers::TEST_SUB)
      expect(a_request(:get, jwks_url)).to have_been_made.twice
    end
  end
end
