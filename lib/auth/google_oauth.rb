# frozen_string_literal: true

require "base64"
require "digest"
require "faraday"
require "json"
require "jwt"
require "rack/utils"
require "securerandom"
require "uri"

module SchoolBell
  module Auth
    class OAuthError < StandardError; end
    class StateMismatchError < OAuthError; end
    class InvalidIdTokenError < OAuthError; end
    class InsufficientScopeError < OAuthError; end
    class InvalidGrantError < OAuthError; end

    class GoogleOAuth
      CALENDAR_SCOPE = "https://www.googleapis.com/auth/calendar.events"
      SCOPES = "openid email profile #{CALENDAR_SCOPE}".freeze
      AUTH_ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth"
      TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token"
      REVOKE_ENDPOINT = "https://oauth2.googleapis.com/revoke"
      JWKS_ENDPOINT = "https://www.googleapis.com/oauth2/v3/certs"
      VALID_ISSUERS = ["https://accounts.google.com", "accounts.google.com"].freeze
      DEFAULT_HTTP_TIMEOUT = 10

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(client_id:, client_secret:, redirect_uri:, allowlist_gate:,
                     token_cipher: nil, repo: nil, http_client: nil)
        @client_id = client_id
        @client_secret = client_secret
        @redirect_uri = redirect_uri
        @allowlist_gate = allowlist_gate
        @token_cipher = token_cipher
        @repo = repo
        @http = http_client || Faraday.new { |f| f.options.timeout = DEFAULT_HTTP_TIMEOUT }
      end

      def authorization_url(reconsent: false)
        state = SecureRandom.urlsafe_base64(32)
        nonce = SecureRandom.urlsafe_base64(32)
        code_verifier = SecureRandom.urlsafe_base64(48)
        code_challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false)

        params = {
          client_id: @client_id,
          redirect_uri: @redirect_uri,
          response_type: "code",
          scope: SCOPES,
          access_type: "offline",
          include_granted_scopes: "false",
          state: state,
          nonce: nonce,
          code_challenge: code_challenge,
          code_challenge_method: "S256"
        }
        params[:prompt] = "consent" if reconsent

        uri = URI.parse(AUTH_ENDPOINT)
        uri.query = URI.encode_www_form(params)

        { url: uri.to_s, state: state, nonce: nonce, code_verifier: code_verifier }
      end

      def exchange_code(code:, state:, expected_state:, expected_nonce:, code_verifier:)
        verify_state!(state, expected_state)
        token_data = request_tokens(
          grant_type: "authorization_code",
          code: code,
          redirect_uri: @redirect_uri,
          code_verifier: code_verifier
        )

        verify_scope!(token_data["scope"])
        claims = verify_id_token!(token_data["id_token"], expected_nonce: expected_nonce)
        email = @allowlist_gate.authorize!(email: claims["email"], email_verified: claims["email_verified"])
        sub = claims.fetch("sub")

        persist_tokens(sub: sub, email: email, token_data: token_data)

        {
          sub: sub,
          email: email,
          access_token: token_data["access_token"],
          expires_in: token_data["expires_in"],
          scope: token_data["scope"],
          refresh_token_present: !token_data["refresh_token"].to_s.empty?
        }
      end

      def refresh_access_token(sub:)
        record = @repo&.get_oauth_token(sub)
        encrypted = record&.dig(:encrypted_refresh_token)
        raise OAuthError, "No stored refresh token for user" unless encrypted
        raise OAuthError, "Token cipher not configured" unless @token_cipher

        refresh_token = @token_cipher.decrypt(encrypted, sub: sub)
        token_data = request_tokens(grant_type: "refresh_token", refresh_token: refresh_token)

        store_token_record(sub: sub, email: record[:email], token_data: token_data)

        {
          access_token: token_data["access_token"],
          expires_in: token_data["expires_in"],
          scope: token_data["scope"]
        }
      end

      def revoke(token)
        return false if token.nil? || token.to_s.strip.empty?

        response = @http.post(
          REVOKE_ENDPOINT,
          URI.encode_www_form(token: token),
          { "Content-Type" => "application/x-www-form-urlencoded" }
        )
        response.status == 200
      rescue StandardError
        false
      end

      private

      def verify_state!(state, expected_state)
        return if secure_token_match?(state, expected_state)

        raise StateMismatchError, "OAuth state mismatch"
      end

      def verify_scope!(scope_str)
        granted = scope_str.to_s.split(/\s+/)
        return if granted.include?(CALENDAR_SCOPE)

        raise InsufficientScopeError, "Missing required scope: #{CALENDAR_SCOPE}"
      end

      def request_tokens(params)
        body = URI.encode_www_form(params.merge(client_id: @client_id, client_secret: @client_secret))
        response = @http.post(
          TOKEN_ENDPOINT,
          body,
          { "Content-Type" => "application/x-www-form-urlencoded" }
        )
        parsed = JSON.parse(response.body)
        return parsed if response.status == 200

        raise InvalidGrantError, "OAuth invalid_grant error" if parsed["error"] == "invalid_grant"

        raise OAuthError, "OAuth token request failed (#{response.status})"
      rescue Faraday::Error => e
        raise OAuthError, "OAuth token request failed: #{e.class}"
      rescue JSON::ParserError
        raise OAuthError, "OAuth token endpoint returned invalid JSON"
      end

      def verify_id_token!(id_token, expected_nonce:)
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

      def persist_tokens(sub:, email:, token_data:)
        return unless @repo && @token_cipher

        raw_refresh = token_data["refresh_token"]
        encrypted_refresh = raw_refresh.to_s.empty? ? nil : @token_cipher.encrypt(raw_refresh, sub: sub)

        store_token_record(
          sub: sub,
          email: email,
          token_data: token_data,
          encrypted_refresh_token: encrypted_refresh
        )
      end

      def store_token_record(sub:, email:, token_data:, encrypted_refresh_token: nil)
        @repo.upsert_oauth_token(
          sub: sub,
          email: email,
          encrypted_refresh_token: encrypted_refresh_token,
          access_token: token_data["access_token"],
          expires_at: compute_expires_at(token_data["expires_in"]),
          scope: token_data["scope"]
        )
      end

      def compute_expires_at(expires_in)
        return nil unless expires_in

        Time.now.utc + Integer(expires_in)
      end
    end
  end
end
