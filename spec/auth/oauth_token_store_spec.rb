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

    it "passes nil encrypted_refresh_token when refresh_token is blank or omitted" do
      store.persist(sub: sub, email: email,
                    token_data: { "access_token" => AuthTestHelpers::TEST_ACCESS_TOKEN, "refresh_token" => "" })

      expect(repo).to have_received(:upsert_oauth_token).with(
        hash_including(sub: sub, email: email, encrypted_refresh_token: nil, expires_at: nil)
      )
    end

    it "persists nil instead of encrypting a whitespace-only refresh_token" do
      store.persist(sub: sub, email: email,
                    token_data: { "access_token" => AuthTestHelpers::TEST_ACCESS_TOKEN, "refresh_token" => "   " })

      expect(repo).to have_received(:upsert_oauth_token).with(
        hash_including(sub: sub, email: email, encrypted_refresh_token: nil)
      )
    end

    ["abc", "3600.0", true, [3600], Float::INFINITY].each do |bad_expires_in|
      it "persists expires_at nil for malformed expires_in #{bad_expires_in.inspect} instead of raising" do
        upsert_args = capture_oauth_upsert(repo)

        expect do
          store.persist(sub: sub, email: email,
                        token_data: { "access_token" => AuthTestHelpers::TEST_ACCESS_TOKEN, "refresh_token" => "",
                                      "expires_in" => bad_expires_in })
        end.not_to raise_error

        expect(upsert_args).to include(sub: sub) # Non-vacuous: upsert really happened.
        expect(upsert_args[:expires_at]).to be_nil
      end
    end

    it "is a no-op when repo or token_cipher is not configured" do
      stateless = described_class.new
      expect { stateless.persist(sub: sub, email: email, token_data: {}) }.not_to raise_error
      expect(repo).not_to have_received(:upsert_oauth_token)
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
                                              .and_raise(Google::Cloud::UnavailableError.new("transient"))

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

    it "is best-effort when the metadata upsert fails with a Firestore error" do
      allow(repo).to receive(:upsert_oauth_token)
        .and_raise(Google::Cloud::UnavailableError.new("transient"))

      expect do
        store.record_refreshed_token(sub: sub, email: email, token_data: refreshed_token_data)
      end.not_to raise_error
    end

    it "is best-effort when the rotated-token persist fails with a Firestore error" do
      allow(repo).to receive(:upsert_oauth_token)
        .and_raise(Google::Cloud::UnavailableError.new("transient"))

      expect do
        store.record_refreshed_token(sub: sub, email: email, token_data: rotated_token_data)
      end.not_to raise_error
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

    it "propagates Firestore load failures raw" do
      allow(repo).to receive(:get_oauth_token).with(sub)
                                              .and_raise(Google::Cloud::UnavailableError.new("transient"))

      expect { store.oauth_token_record(sub: sub) }
        .to raise_error(Google::Cloud::UnavailableError)
    end
  end

  describe "#refresh_token_present?" do
    it "is true when the stored record has an encrypted refresh token" do
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub, email: email, encrypted_refresh_token: { ciphertext: "x" }
      )

      expect(store.refresh_token_present?(sub: sub)).to be(true)
    end

    it "is false when the stored record has no encrypted refresh token" do
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub, email: email, encrypted_refresh_token: nil
      )

      expect(store.refresh_token_present?(sub: sub)).to be(false)
    end

    it "is false when no record is stored" do
      expect(store.refresh_token_present?(sub: sub)).to be(false)
    end

    it "is false when no repo is configured" do
      repo_less = described_class.new(repo: nil, token_cipher: token_cipher)

      expect(repo_less.refresh_token_present?(sub: sub)).to be(false)
    end

    it "propagates Firestore load failures raw (preserving the callback 500)" do
      allow(repo).to receive(:get_oauth_token).with(sub)
                                              .and_raise(Google::Cloud::UnavailableError.new("transient"))

      expect { store.refresh_token_present?(sub: sub) }
        .to raise_error(Google::Cloud::UnavailableError)
    end
  end

  describe "#decrypt_refresh_token_if_present" do
    it "returns the decrypted refresh token when one is stored" do
      stub_stored_refresh_token(repo, cipher: token_cipher, sub: sub, email: email)

      expect(store.decrypt_refresh_token_if_present(sub: sub)).to eq(AuthTestHelpers::TEST_STORED_REFRESH_TOKEN)
    end

    it "returns nil when no record is stored" do
      expect(store.decrypt_refresh_token_if_present(sub: sub)).to be_nil
    end

    it "returns nil when the stored record has no encrypted refresh token" do
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub, email: email, encrypted_refresh_token: nil
      )

      expect(store.decrypt_refresh_token_if_present(sub: sub)).to be_nil
    end

    it "returns nil when no repo is configured" do
      repo_less = described_class.new(repo: nil, token_cipher: token_cipher)

      expect(repo_less.decrypt_refresh_token_if_present(sub: sub)).to be_nil
    end

    it "propagates DecryptionError when the stored token cannot be decrypted" do
      allow(repo).to receive(:get_oauth_token).with(sub).and_return(
        sub: sub, email: email,
        encrypted_refresh_token: { ciphertext: "bad", iv: "bad", auth_tag: "bad", key_version: 1 }
      )

      expect { store.decrypt_refresh_token_if_present(sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError)
    end

    it "propagates Firestore load failures raw (preserving the disconnect 500)" do
      allow(repo).to receive(:get_oauth_token).with(sub)
                                              .and_raise(Google::Cloud::UnavailableError.new("transient"))

      expect { store.decrypt_refresh_token_if_present(sub: sub) }
        .to raise_error(Google::Cloud::UnavailableError)
    end

    it "raises OAuthError when a token is stored but no cipher is configured" do
      stub_stored_refresh_token(repo, cipher: token_cipher, sub: sub, email: email)
      cipher_less = described_class.new(repo: repo, token_cipher: nil)

      expect { cipher_less.decrypt_refresh_token_if_present(sub: sub) }
        .to raise_error(SchoolBell::Auth::OAuthError, "Token cipher not configured")
    end
  end
end
