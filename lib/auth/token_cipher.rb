# frozen_string_literal: true

require "base64"
require "openssl"

module SchoolBell
  module Auth
    class DecryptionError < StandardError; end

    class TokenCipher
      CIPHER_ALGORITHM = "aes-256-gcm"
      IV_BYTES = 12
      KEY_BYTES = 32
      AUTH_TAG_BYTES = 16
      REQUIRED_FIELDS = %w[ciphertext iv auth_tag key_version].freeze

      def initialize(key:, key_version: 1, keyring: {})
        validate_key!(key)
        @key_version = Integer(key_version)
        @keyring = keyring.transform_keys { |k| Integer(k) }.merge(@key_version => key).freeze
        @keyring.each_value { |k| validate_key!(k) }
      end

      def encrypt(plaintext, sub:)
        validate_sub!(sub)

        iv = OpenSSL::Random.random_bytes(IV_BYTES)
        cipher = OpenSSL::Cipher.new(CIPHER_ALGORITHM)
        cipher.encrypt
        cipher.key = @keyring.fetch(@key_version)
        cipher.iv = iv
        cipher.auth_data = aad_for(sub)

        ciphertext = apply_cipher(cipher, plaintext.to_s)
        auth_tag = cipher.auth_tag(AUTH_TAG_BYTES)

        {
          ciphertext: Base64.strict_encode64(ciphertext),
          iv: Base64.strict_encode64(iv),
          auth_tag: Base64.strict_encode64(auth_tag),
          key_version: @key_version
        }
      end

      def decrypt(payload, sub:)
        validate_sub!(sub)
        normalized = normalize_payload(payload)
        key = resolve_key(normalized.fetch("key_version"))
        iv = decode_exact_length(normalized, "iv", IV_BYTES)
        auth_tag = decode_exact_length(normalized, "auth_tag", AUTH_TAG_BYTES)
        ciphertext = decode_field(normalized.fetch("ciphertext"))

        cipher = OpenSSL::Cipher.new(CIPHER_ALGORITHM)
        cipher.decrypt
        cipher.key = key
        cipher.iv = iv
        cipher.auth_tag = auth_tag
        cipher.auth_data = aad_for(sub)

        apply_cipher(cipher, ciphertext)
      rescue OpenSSL::Cipher::CipherError => e
        raise DecryptionError, "Token decryption failed: #{e.message}"
      end

      private

      def apply_cipher(cipher, bytes)
        (bytes.empty? ? +"" : cipher.update(bytes)) + cipher.final
      end

      def validate_key!(key)
        return if key.is_a?(String) && key.bytesize == KEY_BYTES

        raise ArgumentError, "Encryption key must be exactly #{KEY_BYTES} bytes"
      end

      def validate_sub!(sub)
        return if sub.is_a?(String) && !sub.strip.empty?

        raise ArgumentError, "sub must be a non-empty string"
      end

      def aad_for(sub)
        "oauth_tokens:#{sub}"
      end

      def normalize_payload(payload)
        raise DecryptionError, "Missing encrypted token payload" unless payload.is_a?(Hash)

        stringified = payload.transform_keys(&:to_s)
        missing = REQUIRED_FIELDS.select { |f| stringified[f].nil? }
        raise DecryptionError, "Missing required token fields: #{missing.join(", ")}" unless missing.empty?

        stringified
      end

      def resolve_key(version)
        ver = Integer(version)
        @keyring.fetch(ver) do
          raise DecryptionError, "Unknown key_version: #{ver}"
        end
      rescue ArgumentError, TypeError
        raise DecryptionError, "Invalid key_version"
      end

      def decode_exact_length(normalized, field, expected_bytes)
        bytes = decode_field(normalized.fetch(field))
        raise DecryptionError, "Invalid #{field} length" unless bytes.bytesize == expected_bytes

        bytes
      end

      def decode_field(encoded)
        Base64.strict_decode64(encoded.to_s)
      rescue ArgumentError
        raise DecryptionError, "Invalid base64 encoding in token payload"
      end
    end
  end
end
