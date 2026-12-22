# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/auth/token_cipher"

RSpec.describe SchoolBell::Auth::TokenCipher do
  let(:key) { OpenSSL::Random.random_bytes(32) }
  let(:cipher) { described_class.new(key: key, key_version: 1) }
  let(:sub) { "google-sub-123456" }
  let(:plaintext) { "1//0g_fake_refresh_token_secret" }

  def tamper_field(encrypted, field)
    raw = Base64.strict_decode64(encrypted[field])
    raw.setbyte(0, raw.getbyte(0) ^ 0xFF)
    encrypted.merge(field => Base64.strict_encode64(raw))
  end

  describe "DecryptionError" do
    it "is a direct StandardError subclass, critically not an OAuthError" do
      expect(SchoolBell::Auth::DecryptionError).to be < StandardError
      expect(SchoolBell::Auth::DecryptionError.ancestors)
        .not_to include(SchoolBell::Auth::OAuthError)
    end
  end

  describe "#initialize" do
    it "raises ArgumentError when key is not 32 bytes" do
      expect { described_class.new(key: "too-short") }.to raise_error(ArgumentError, /32 bytes/)
    end

    it "raises ArgumentError when key is nil" do
      expect { described_class.new(key: nil) }.to raise_error(ArgumentError, /32 bytes/)
    end

    it "supports a keyring of multiple versions for key rotation" do
      old_key = OpenSSL::Random.random_bytes(32)
      new_key = OpenSSL::Random.random_bytes(32)
      old_cipher = described_class.new(key: old_key, key_version: 1)
      rotated_cipher = described_class.new(key: new_key, key_version: 2, keyring: { 1 => old_key, 2 => new_key })

      encrypted = old_cipher.encrypt(plaintext, sub: sub)
      expect(encrypted[:key_version]).to eq(1)
      expect(rotated_cipher.decrypt(encrypted, sub: sub)).to eq(plaintext)
    end
  end

  describe "#encrypt and #decrypt" do
    # Memoization-safe: tamper_field/merge/transform_keys return copies and
    # never mutate this hash; each example still gets a fresh IV.
    let(:encrypted) { cipher.encrypt(plaintext, sub: sub) }

    it "round-trips plaintext with AES-256-GCM bound to sub AAD" do
      expect(encrypted).to include(:ciphertext, :iv, :auth_tag, :key_version)
      expect(encrypted[:key_version]).to eq(1)
      expect(Base64.strict_decode64(encrypted[:iv]).bytesize).to eq(12)
      expect(Base64.strict_decode64(encrypted[:auth_tag]).bytesize).to eq(16)
      expect(encrypted[:ciphertext]).not_to include(plaintext)

      decrypted = cipher.decrypt(encrypted, sub: sub)
      expect(decrypted).to eq(plaintext)
    end

    it "uses a fresh 12-byte random IV on every encrypt call" do
      first = cipher.encrypt(plaintext, sub: sub)
      second = cipher.encrypt(plaintext, sub: sub)

      expect(first[:iv]).not_to eq(second[:iv])
      expect(first[:ciphertext]).not_to eq(second[:ciphertext])
    end

    it "accepts string-keyed payload hashes from Firestore" do
      string_keyed = encrypted.transform_keys(&:to_s)

      expect(cipher.decrypt(string_keyed, sub: sub)).to eq(plaintext)
    end

    it "raises DecryptionError when sub (AAD) does not match" do
      expect { cipher.decrypt(encrypted, sub: "different-sub") }
        .to raise_error(SchoolBell::Auth::DecryptionError, /decryption failed/i)
    end

    it "raises DecryptionError when ciphertext is tampered" do
      expect { cipher.decrypt(tamper_field(encrypted, :ciphertext), sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError)
    end

    it "raises DecryptionError when auth_tag is tampered" do
      expect { cipher.decrypt(tamper_field(encrypted, :auth_tag), sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError)
    end

    it "raises DecryptionError when key_version is unknown or mismatched" do
      wrong_version = encrypted.merge(key_version: 99)

      expect { cipher.decrypt(wrong_version, sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError, /unknown key_version/i)
    end

    [nil, { ciphertext: "abc" }].each do |bad_payload|
      it "raises DecryptionError when payload is #{bad_payload.inspect}" do
        expect { cipher.decrypt(bad_payload, sub: sub) }
          .to raise_error(SchoolBell::Auth::DecryptionError, /missing/i)
      end
    end

    it "raises DecryptionError when key_version is non-numeric" do
      bad_version = { ciphertext: "abc", iv: "abc", auth_tag: "abc", key_version: "bad" }

      expect { cipher.decrypt(bad_version, sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError, /invalid key_version/i)
    end

    it "raises DecryptionError when payload has invalid base64" do
      bad_payload = { ciphertext: "!!!", iv: "!!!", auth_tag: "!!!", key_version: 1 }

      expect { cipher.decrypt(bad_payload, sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError, /invalid/i)
    end

    it "raises ArgumentError when sub is blank" do
      expect { cipher.encrypt(plaintext, sub: " ") }.to raise_error(ArgumentError, /sub/)
      expect { cipher.decrypt({}, sub: nil) }.to raise_error(ArgumentError, /sub/)
    end

    it "raises DecryptionError when auth_tag is truncated" do
      truncated = Base64.strict_decode64(encrypted[:auth_tag]).byteslice(0, 4)
      tampered = encrypted.merge(auth_tag: Base64.strict_encode64(truncated))

      expect { cipher.decrypt(tampered, sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError, /auth_tag/i)
    end

    it "raises DecryptionError on invalid IV length instead of ArgumentError" do
      expect { cipher.decrypt(encrypted.merge(iv: Base64.strict_encode64("short")), sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError, /iv/i)
    end

    it "raises DecryptionError on empty ciphertext instead of ArgumentError" do
      expect { cipher.decrypt(encrypted.merge(ciphertext: ""), sub: sub) }
        .to raise_error(SchoolBell::Auth::DecryptionError)
    end

    it "round-trips empty plaintext without raising ArgumentError" do
      encrypted = cipher.encrypt("", sub: sub)
      expect(cipher.decrypt(encrypted, sub: sub)).to eq("")
    end
  end
end
