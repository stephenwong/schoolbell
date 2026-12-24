# frozen_string_literal: true

require "spec_helper"
require "openssl"
require_relative "../../lib/auth/token_cipher"
require_relative "../../lib/auth/errors"
require_relative "../../lib/auth/oauth_token_store"
require_relative "../support/auth_test_helpers"

RSpec.describe SchoolBell::Auth::OAuthTokenStore do
  include AuthTestHelpers

  let(:token_cipher) { build_token_cipher }
  let(:repo) { build_oauth_repo_double }
  let(:store) { described_class.new(repo: repo, token_cipher: token_cipher) }
  let(:sub) { AuthTestHelpers::TEST_SUB }
  let(:email) { AuthTestHelpers::TEST_EMAIL }
  let(:scope) { AuthTestHelpers::TEST_REQUIRED_SCOPE }
  let(:firestore_unavailable) { SchoolBell::Store::FirestoreRestClient::Error.new("transient", status_code: 503) }

  describe "#persist" do
    it "encrypts refresh token with sub-bound AAD and upserts record" do
      token_data = {
        "access_token" => AuthTestHelpers::TEST_ACCESS_TOKEN,
        "refresh_token" => AuthTestHelpers::TEST_REFRESH_TOKEN,
        "expires_in" => 3600,
        "scope" => scope
      }
      upsert_args = capture_oauth_upsert(repo)

      store.persist(sub: sub, email: email, token_data: token_data)

      expect(upsert_args[:sub]).to eq(sub)
      expect(upsert_args[:email]).to eq(email)
      expect(upsert_args[:scope]).to eq(scope)
      expect(upsert_args[:expires_at]).to be_a(Time)
      expect(token_cipher.decrypt(upsert_args[:encrypted_refresh_token], sub: sub))
        .to eq(AuthTestHelpers::TEST_REFRESH_TOKEN)
    end

    it "stores no token when the refresh_token is blank or left out" do
      tokens = { "left out" => {}, "empty" => { "refresh_token" => "" }, "spaces" => { "refresh_token" => "   " } }
      stored = tokens.transform_values do |token|
        upsert_args = capture_oauth_upsert(repo)
        store.persist(sub: sub, email: email,
                      token_data: { "access_token" => AuthTestHelpers::TEST_ACCESS_TOKEN }.merge(token))
        upsert_args.slice(:sub, :email, :encrypted_refresh_token, :expires_at)
      end

      expect(stored).to eq(tokens.transform_values do
        { sub: sub, email: email, encrypted_refresh_token: nil, expires_at: nil }
      end)
    end

    it "stores no expiry, instead of raising, when expires_in is not a number" do
      bad = ["abc", "3600.0", true, [3600], Float::INFINITY]
      stored = bad.to_h do |expires_in|
        upsert_args = capture_oauth_upsert(repo)
        store.persist(sub: sub, email: email, token_data: { "expires_in" => expires_in })
        [expires_in, upsert_args.slice(:sub, :expires_at)]
      end

      expect(stored).to eq(bad.to_h { |expires_in| [expires_in, { sub: sub, expires_at: nil }] })
    end
  end

  describe "#decrypt_refresh_token" do
    it "returns decrypted refresh_token and email for stored record" do
      stub_stored_refresh_token(repo, cipher: token_cipher, sub: sub, email: email)

      result = store.decrypt_refresh_token(sub: sub)

      expect(result).to eq(refresh_token: AuthTestHelpers::TEST_STORED_REFRESH_TOKEN, email: email)
    end

    it "raises InvalidGrantError (subclass of OAuthError) when no stored refresh token exists" do
      expect(SchoolBell::Auth::InvalidGrantError).to be < SchoolBell::Auth::OAuthError
      expect { store.decrypt_refresh_token(sub: "missing-sub") }
        .to raise_error(SchoolBell::Auth::InvalidGrantError, "No stored refresh token for user")
    end

    it "raises InvalidGrantError when no repo is configured instead of reading a token" do
      repo_less = described_class.new(repo: nil, token_cipher: token_cipher)

      expect { repo_less.decrypt_refresh_token(sub: sub) }
        .to raise_error(SchoolBell::Auth::InvalidGrantError, "No stored refresh token for user")
    end

    it "wraps Firestore read failures in OAuthError" do
      allow(repo).to receive(:get_oauth_token).with(sub)
                                              .and_raise(firestore_unavailable)

      expect { store.decrypt_refresh_token(sub: sub) }
        .to raise_error(SchoolBell::Auth::OAuthError, /Failed to load stored refresh token/)
    end

    it "raises OAuthError when token_cipher is not configured" do
      stub_stored_refresh_token(repo, cipher: token_cipher, sub: sub, email: email)
      cipherless = described_class.new(repo: repo, token_cipher: nil)

      expect { cipherless.decrypt_refresh_token(sub: sub) }
        .to raise_error(SchoolBell::Auth::OAuthError, "Token cipher not configured")
    end
  end

  describe "#record_refreshed_token" do
    let(:refreshed_token_data) do
      { "access_token" => AuthTestHelpers::TEST_REFRESHED_ACCESS_TOKEN, "expires_in" => 3600, "scope" => scope }
    end
    let(:rotated_token_data) { refreshed_token_data.merge("refresh_token" => AuthTestHelpers::TEST_ROTATED_REFRESH_TOKEN) }

    it "is a no-op returning nil when no repo is configured" do
      repo_less = described_class.new(repo: nil, token_cipher: token_cipher)

      result = repo_less.record_refreshed_token(sub: sub, email: email, token_data: refreshed_token_data)

      expect(result).to be_nil
    end

    it "upserts metadata without overwriting encrypted_refresh_token when no token rotates" do
      upsert_args = capture_oauth_upsert(repo)

      store.record_refreshed_token(sub: sub, email: email, token_data: refreshed_token_data)

      expect(upsert_args[:sub]).to eq(sub)
      expect(upsert_args[:email]).to eq(email)
      expect(upsert_args[:encrypted_refresh_token]).to be_nil
      expect(upsert_args[:scope]).to eq(scope)
    end

    it "encrypts and persists a rotated refresh_token" do
      upsert_args = capture_oauth_upsert(repo)

      store.record_refreshed_token(sub: sub, email: email, token_data: rotated_token_data)

      expect(token_cipher.decrypt(upsert_args[:encrypted_refresh_token], sub: sub))
        .to eq(AuthTestHelpers::TEST_ROTATED_REFRESH_TOKEN)
    end

    it "treats a whitespace-only refresh_token as no rotation" do
      store.record_refreshed_token(sub: sub, email: email,
                                   token_data: refreshed_token_data.merge("refresh_token" => "   "))

      expect(repo).to have_received(:upsert_oauth_token)
        .with(hash_including(encrypted_refresh_token: nil))
    end

    it "metadata path does not require a token cipher (repo-only guard)" do
      cipher_less = described_class.new(repo: repo, token_cipher: nil)

      cipher_less.record_refreshed_token(sub: sub, email: email, token_data: refreshed_token_data)

      expect(repo).to have_received(:upsert_oauth_token)
        .with(hash_including(sub: sub, email: email, encrypted_refresh_token: nil))
    end

    it "rotated path is a no-op when no token cipher is configured (persist guard)" do
      cipher_less = described_class.new(repo: repo, token_cipher: nil)

      result = cipher_less.record_refreshed_token(sub: sub, email: email, token_data: rotated_token_data)

      expect(result).to be_nil
      expect(repo).not_to have_received(:upsert_oauth_token)
    end

    it "carries on when saving fails, with or without a new token" do
      allow(repo).to receive(:upsert_oauth_token).and_raise(firestore_unavailable)

      [refreshed_token_data, rotated_token_data].each do |token_data|
        expect { store.record_refreshed_token(sub: sub, email: email, token_data: token_data) }.not_to raise_error
      end
    end

    it "propagates encrypt ArgumentError instead of swallowing it as best-effort" do
      expect do
        store.record_refreshed_token(sub: " ", email: email, token_data: rotated_token_data)
      end.to raise_error(ArgumentError, /sub/)
    end
  end

  describe "#oauth_token_record" do
    it "returns the raw stored record (settings connected-badge semantics)" do
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub, email: email, encrypted_refresh_token: ""
      )

      expect(store.oauth_token_record(sub: sub))
        .to eq(sub: sub, email: email, encrypted_refresh_token: "")
    end

    it "is nil when no record is stored or no repo is configured" do
      repo_less = described_class.new(repo: nil, token_cipher: token_cipher)

      expect(store.oauth_token_record(sub: sub)).to be_nil
      expect(repo_less.oauth_token_record(sub: sub)).to be_nil
    end
  end

  # The callback and disconnect pages answer these with a 500.
  it "passes Firestore load failures on as they are from all three readers" do
    allow(repo).to receive(:get_oauth_token).with(sub).and_raise(firestore_unavailable)

    %i[oauth_token_record refresh_token_present? decrypt_refresh_token_if_present].each do |reader|
      expect { store.public_send(reader, sub: sub) }
        .to raise_error(SchoolBell::Store::FirestoreRestClient::Error), reader.to_s
    end
  end

  describe "#refresh_token_present?" do
    it "is true only when a stored record holds an encrypted refresh token" do
      repo_less = described_class.new(repo: nil, token_cipher: token_cipher)
      answers = { "no record" => store.refresh_token_present?(sub: sub),
                  "no repo" => repo_less.refresh_token_present?(sub: sub) }
      { "a token" => { ciphertext: "x" }, "no token" => nil }.each do |name, token|
        allow(repo).to receive(:get_oauth_token).with(sub).and_return(sub: sub, email: email,
                                                                      encrypted_refresh_token: token)
        answers[name] = store.refresh_token_present?(sub: sub)
      end

      expect(answers).to eq("no record" => false, "no repo" => false, "a token" => true, "no token" => false)
    end
  end

  describe "#decrypt_refresh_token_if_present" do
    it "returns the decrypted refresh token when one is stored" do
      stub_stored_refresh_token(repo, cipher: token_cipher, sub: sub, email: email)

      expect(store.decrypt_refresh_token_if_present(sub: sub)).to eq(AuthTestHelpers::TEST_STORED_REFRESH_TOKEN)
    end

    it "returns nil with no record, no token or no repo" do
      repo_less = described_class.new(repo: nil, token_cipher: token_cipher)
      expect(store.decrypt_refresh_token_if_present(sub: sub)).to be_nil
      expect(repo_less.decrypt_refresh_token_if_present(sub: sub)).to be_nil

      allow(repo).to receive(:get_oauth_token).with(sub).and_return(sub: sub, email: email,
                                                                    encrypted_refresh_token: nil)
      expect(store.decrypt_refresh_token_if_present(sub: sub)).to be_nil
    end

    it "propagates DecryptionError when the stored token cannot be decrypted" do
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub, email: email,
        encrypted_refresh_token: { ciphertext: "bad", iv: "bad", auth_tag: "bad", key_version: 1 }
      )

      expect { store.decrypt_refresh_token_if_present(sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError)
    end

    it "raises OAuthError when a token is stored but no cipher is configured" do
      stub_stored_refresh_token(repo, cipher: token_cipher, sub: sub, email: email)
      cipher_less = described_class.new(repo: repo, token_cipher: nil)

      expect { cipher_less.decrypt_refresh_token_if_present(sub: sub) }
        .to raise_error(SchoolBell::Auth::OAuthError, "Token cipher not configured")
    end
  end
end
