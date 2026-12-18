# frozen_string_literal: true

require "faraday"
require "json"
require "jwt"
require "rack/utils"

module SchoolBell
  module Auth
    class IdTokenVerifier
      JWKS_ENDPOINT = "https://www.googleapis.com/oauth2/v3/certs"
      VALID_ISSUERS = ["https://accounts.google.com", "accounts.google.com"].freeze

      def initialize(client_id:, http_client:)
        @client_id = client_id
        @http = http_client
      end

      def verify!(id_token, expected_nonce:)
        raise InvalidIdTokenError, "Missing id_token" if id_token.to_s.empty?

        jwks = fetch_jwks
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
            verify_iat: true
          }
        )

        verify_nonce!(claims["nonce"], expected_nonce)
        claims
      rescue JWT::DecodeError => e
        raise InvalidIdTokenError, "ID token verification failed: #{e.message}"
      end

      private

      def verify_nonce!(actual_nonce, expected_nonce)
        return if secure_token_match?(actual_nonce, expected_nonce)

        raise InvalidIdTokenError, "ID token nonce mismatch"
      end

      def secure_token_match?(actual, expected)
        a = actual.to_s
        b = expected.to_s
        !a.empty? && !b.empty? && Rack::Utils.secure_compare(a, b)
      end

      def fetch_jwks
        response = @http.get(JWKS_ENDPOINT)
        raise InvalidIdTokenError, "Failed to fetch Google JWKS" unless response.status == 200

        JSON.parse(response.body)
      rescue Faraday::Error => e
        raise InvalidIdTokenError, "Failed to fetch Google JWKS: #{e.class}"
      rescue JSON::ParserError
        raise InvalidIdTokenError, "Invalid Google JWKS JSON"
      end
    end
  end
end
