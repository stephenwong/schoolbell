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

  describe "#initialize" do
    it "raises ArgumentError when the key is not 32 bytes" do
      ["too-short", nil].each do |bad|
        expect { described_class.new(key: bad) }.to raise_error(ArgumentError, /32 bytes/)
      end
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

    it "raises DecryptionError for everything it must refuse" do
      cut_tag = Base64.strict_encode64(Base64.strict_decode64(encrypted[:auth_tag]).byteslice(0, 4))
      garbled = { ciphertext: "!!!", iv: "!!!", auth_tag: "!!!", key_version: 1 }
      refused = {
        "another person's sub" => [encrypted, /decryption failed/i, "different-sub"],
        "changed ciphertext" => [tamper_field(encrypted, :ciphertext), /decryption failed/i],
        "changed tag" => [tamper_field(encrypted, :auth_tag), /decryption failed/i],
        "tag cut short" => [encrypted.merge(auth_tag: cut_tag), /auth_tag/i],
        "short IV" => [encrypted.merge(iv: Base64.strict_encode64("short")), /iv/i],
        "empty ciphertext" => [encrypted.merge(ciphertext: ""), /./],
        "unknown key version" => [encrypted.merge(key_version: 99), /unknown key_version/i],
        "key version that is not a number" => [encrypted.merge(key_version: "bad"), /invalid key_version/i],
        "nothing" => [nil, /missing/i],
        "missing parts" => [{ ciphertext: "abc" }, /missing/i],
        "bad base64" => [garbled, /invalid/i]
      }

      results = refused.transform_values do |(payload, _, other_sub)|
        cipher.decrypt(payload, sub: other_sub || sub)
        :accepted
      rescue SchoolBell::Auth::DecryptionError => e
        e.message
      end

      expect(results).to match(refused.transform_values { |(_, message)| a_string_matching(message) })
    end

    it "raises ArgumentError when sub is blank" do
      expect { cipher.encrypt(plaintext, sub: " ") }.to raise_error(ArgumentError, /sub/)
      expect { cipher.decrypt({}, sub: nil) }.to raise_error(ArgumentError, /sub/)
    end

    it "round-trips empty plaintext without raising ArgumentError" do
      encrypted = cipher.encrypt("", sub: sub)
      expect(cipher.decrypt(encrypted, sub: sub)).to eq("")
    end
  end
end
