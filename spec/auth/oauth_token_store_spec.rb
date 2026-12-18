# frozen_string_literal: true

require "spec_helper"
require "openssl"
require_relative "../../lib/auth/token_cipher"
require_relative "../../lib/auth/google_oauth"
require_relative "../../lib/auth/oauth_token_store"

RSpec.describe SchoolBell::Auth::OAuthTokenStore do
  let(:token_cipher) { SchoolBell::Auth::TokenCipher.new(key: OpenSSL::Random.random_bytes(32)) }
  let(:repo) { instance_double("FirestoreRepo", upsert_oauth_token: {}, get_oauth_token: nil) }
  let(:store) { described_class.new(repo: repo, token_cipher: token_cipher) }
  let(:sub) { "google-sub-1" }
  let(:email) { "parent1@household.test" }
  let(:scope) { "openid email profile https://www.googleapis.com/auth/calendar.events" }

  describe "#persist" do
    it "encrypts refresh token with sub-bound AAD and upserts record" do
      token_data = {
        "access_token" => "ya29.access",
        "refresh_token" => "1//refresh-secret",
        "expires_in" => 3600,
        "scope" => scope
      }

      store.persist(sub: sub, email: email, token_data: token_data)

      expect(repo).to have_received(:upsert_oauth_token) do |args|
        expect(args[:sub]).to eq(sub)
        expect(args[:email]).to eq(email)
        expect(args).not_to have_key(:access_token)
        expect(args[:scope]).to eq(scope)
        expect(args[:expires_at]).to be_a(Time)
        expect(token_cipher.decrypt(args[:encrypted_refresh_token], sub: sub)).to eq("1//refresh-secret")
      end
    end

    it "passes nil encrypted_refresh_token when refresh_token is blank or omitted" do
      store.persist(sub: sub, email: email, token_data: { "access_token" => "ya29.access", "refresh_token" => "" })

      expect(repo).to have_received(:upsert_oauth_token).with(
        hash_including(sub: sub, email: email, encrypted_refresh_token: nil, expires_at: nil)
      )
    end

    it "is a no-op when repo or token_cipher is not configured" do
      stateless = described_class.new
      expect { stateless.persist(sub: sub, email: email, token_data: {}) }.not_to raise_error
      expect(repo).not_to have_received(:upsert_oauth_token)
    end
  end

  describe "#decrypt_refresh_token" do
    it "returns decrypted refresh_token and email for stored record" do
      encrypted = token_cipher.encrypt("1//stored-refresh", sub: sub)
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub,
        email: email,
        encrypted_refresh_token: encrypted
      )

      result = store.decrypt_refresh_token(sub: sub)

      expect(result).to eq(refresh_token: "1//stored-refresh", email: email)
    end

    it "raises OAuthError when no stored refresh token exists" do
      expect { store.decrypt_refresh_token(sub: "missing-sub") }
        .to raise_error(SchoolBell::Auth::OAuthError, "No stored refresh token for user")
    end

    it "raises OAuthError when token_cipher is not configured" do
      encrypted = token_cipher.encrypt("1//stored-refresh", sub: sub)
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub,
        email: email,
        encrypted_refresh_token: encrypted
      )
      cipherless = described_class.new(repo: repo, token_cipher: nil)

      expect { cipherless.decrypt_refresh_token(sub: sub) }
        .to raise_error(SchoolBell::Auth::OAuthError, "Token cipher not configured")
    end
  end

  describe "#update_access_token" do
    it "upserts access token without overwriting encrypted_refresh_token" do
      store.update_access_token(
        sub: sub,
        email: email,
        token_data: { "access_token" => "ya29.refreshed", "expires_in" => 3600, "scope" => scope }
      )

      expect(repo).to have_received(:upsert_oauth_token) do |args|
        expect(args[:sub]).to eq(sub)
        expect(args[:email]).to eq(email)
        expect(args).not_to have_key(:access_token)
        expect(args[:encrypted_refresh_token]).to be_nil
        expect(args[:scope]).to eq(scope)
      end
    end
  end
end
