# frozen_string_literal: true

require "json"
require "jwt"
require_relative "../security/token_compare"
require_relative "errors"
require_relative "http_transport"

module SchoolBell
  module Auth
    class IdTokenVerifier
      JWKS_ENDPOINT = "https://www.googleapis.com/oauth2/v3/certs"
      VALID_ISSUERS = ["https://accounts.google.com", "accounts.google.com"].freeze
      JWKS_CACHE_TTL_SECONDS = 3600
      IAT_LEEWAY_SECONDS = 300

      def initialize(client_id:, http_client:)
        @client_id = client_id
        @http = http_client
        @jwks_mutex = Mutex.new
        @jwks_cache = nil
        @jwks_cached_at = nil
      end

      def verify!(id_token, expected_nonce:)
        raise InvalidIdTokenError, "Missing id_token" if id_token.to_s.empty?

        claims = decode_with_jwks_refresh(id_token)
        verify_nonce!(claims["nonce"], expected_nonce)
        verify_sub!(claims["sub"])
        claims
      rescue JWT::DecodeError => e
        raise InvalidIdTokenError, "ID token verification failed: #{e.message}"
      end

      private

      def decode_with_jwks_refresh(id_token)
        decode_token(id_token, fetch_jwks)
      rescue JWT::SignatureError
        decode_token(id_token, fetch_jwks(force_refresh: true))
      end

      def decode_token(id_token, jwks)
        claims, = JWT.decode(
          id_token,
          nil,
          true,
          {
            algorithms: ["RS256"],
            jwks: jwks,
            iss: VALID_ISSUERS,
            verify_iss: true,
            aud: @client_id,
            verify_aud: true,
            verify_expiration: true,
            verify_iat: { leeway: IAT_LEEWAY_SECONDS }
          }
        )
        claims
      end

      def verify_sub!(sub)
        return if sub.is_a?(String) && !sub.strip.empty?

        raise InvalidIdTokenError, "ID token missing sub claim"
      end

      def verify_nonce!(actual_nonce, expected_nonce)
        return if Security::TokenCompare.secure_match?(actual_nonce, expected_nonce)

        raise InvalidIdTokenError, "ID token nonce mismatch"
      end

      def fetch_jwks(force_refresh: false)
        @jwks_mutex.synchronize do
          now = Time.now.to_f
          if !force_refresh && @jwks_cache && @jwks_cached_at && (now - @jwks_cached_at) < JWKS_CACHE_TTL_SECONDS
            return @jwks_cache
          end

          response = @http.get(JWKS_ENDPOINT)
          raise JwksUnavailableError, "Failed to fetch Google JWKS" unless response.status == 200

          parsed = JSON.parse(response.body.to_s)
          keys = parsed["keys"] if parsed.is_a?(Hash)
          unless keys.is_a?(Array) && !keys.empty? && keys.all?(Hash)
            raise JwksUnavailableError, "Invalid Google JWKS response"
          end

          @jwks_cache = parsed
          @jwks_cached_at = Time.now.to_f
          parsed
        end
      rescue Faraday::Error => e
        raise JwksUnavailableError, "Failed to fetch Google JWKS: #{e.class}"
      rescue JSON::ParserError
        raise JwksUnavailableError, "Invalid Google JWKS JSON"
      end
    end
  end
end
