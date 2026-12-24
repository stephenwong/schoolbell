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

  # The message of the refusal, or :accepted.
  def refusal(token, expected_nonce: valid_nonce, with: verifier)
    with.verify!(token, expected_nonce: expected_nonce)
    :accepted
  rescue SchoolBell::Auth::InvalidIdTokenError => e
    e.message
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

    it "refuses claims that are not ours or not current" do
      claims = {
        "expired" => { exp: Time.now.to_i - 60 }, "wrong audience" => { aud: "other-client-id" },
        "wrong issuer" => { iss: "accounts.example.com" }, "issued far ahead" => { iat: Time.now.to_i + 3600 }
      }

      expect(claims.transform_values { |claim| refusal(build_id_token(claim)) })
        .to match(claims.transform_values { a_string_including("ID token verification failed") })
    end

    it "refuses a token without a usable sub" do
      subs = { "nil" => nil, "empty" => "", "spaces" => "   ", "a number" => 123_456 }

      expect(subs.transform_values { |bad| refusal(build_id_token({ sub: bad })) })
        .to match(subs.transform_values { a_string_including("sub") })
    end

    it "raises InvalidIdTokenError when id_token is nil or empty" do
      expect { verify_token!(nil) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Missing id_token/)
      expect { verify_token!("") }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /Missing id_token/)
    end

    it "refuses a nonce that does not match" do
      results = {
        "another nonce" => refusal(build_id_token({ nonce: "wrong-nonce" })),
        "empty in the token" => refusal(build_id_token({ nonce: "" })),
        "none expected" => refusal(build_id_token, expected_nonce: "")
      }

      expect(results).to match(results.transform_values { a_string_including("nonce mismatch") })
    end

    it "raises InvalidIdTokenError on wrong signing key" do
      expect { verify_token!(build_id_token(key: other_rsa_key)) }
        .to raise_error(SchoolBell::Auth::InvalidIdTokenError, /ID token verification failed/)
    end

    it "refuses every token while the key server is in trouble" do
      troubles = {
        "non-200" => [{ status: 503, body: "" }, "Failed to fetch Google JWKS"],
        "network error" => [{ raise_error: Faraday::ConnectionFailed.new("offline") },
                            "Failed to fetch Google JWKS: Faraday::ConnectionFailed"],
        "not JSON" => [{ body: "not-json" }, "Invalid Google JWKS JSON"],
        "a number" => [{ body: "123" }, "Invalid Google JWKS"],
        "null" => [{ body: "null" }, "Invalid Google JWKS"]
      }

      results = troubles.transform_values do |(reply, _message)|
        stub_jwks(url: jwks_url, **reply)
        refusal(build_id_token)
      end

      expect(results).to match(troubles.transform_values { |(_reply, message)| a_string_including(message) })
    end

    it "does not remember a bad key list, so the next call fetches again" do
      bodies = ['{"keys":123}', "{}", "123"]
      results = bodies.to_h do |body|
        WebMock.reset!
        stub_jwks_sequence(body, jwks_payload, url: jwks_url)
        fresh = described_class.new(client_id: client_id, http_client: http_client)
        first = refusal(build_id_token, with: fresh)
        second = fresh.verify!(build_id_token, expected_nonce: valid_nonce)["sub"]
        expect(a_request(:get, jwks_url)).to have_been_made.twice
        [body, [first, second]]
      end

      expect(results).to match(bodies.to_h do |body|
        [body, [a_string_including("Invalid Google JWKS"), AuthTestHelpers::TEST_SUB]]
      end)
    end

    it "keeps Google's signing keys for an hour" do
      start = Time.now
      { 0 => 1, 3599 => 1, 3601 => 2 }.each do |seconds_later, fetches|
        allow(Time).to receive(:now).and_return(start + seconds_later)
        verify_token!(build_id_token)

        expect(a_request(:get, jwks_url)).to have_been_made.times(fetches)
      end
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
