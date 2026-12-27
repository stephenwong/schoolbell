# frozen_string_literal: true

require "base64"
require "digest"
require "json"
require "securerandom"
require "uri"
require_relative "../security/token_compare"
require_relative "errors"
require_relative "http_transport"
require_relative "id_token_verifier"
require_relative "oauth_token_store"

module SchoolBell
  module Auth
    class GoogleOAuth
      CALENDAR_SCOPE = "https://www.googleapis.com/auth/calendar.events"
      SCOPES = "openid email profile #{CALENDAR_SCOPE}".freeze
      AUTH_ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth"
      TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token"
      REVOKE_ENDPOINT = "https://oauth2.googleapis.com/revoke"
      DEFAULT_HTTP_TIMEOUT = 10

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(client_id:, client_secret:, redirect_uri:, allowlist_gate:,
                     token_cipher: nil, repo: nil, http_client: nil,
                     id_token_verifier: nil, token_store: nil)
        @client_id = client_id
        @client_secret = client_secret
        @redirect_uri = redirect_uri
        @allowlist_gate = allowlist_gate
        @http = http_client || PersistentHttpTransport.new(
          open_timeout: DEFAULT_HTTP_TIMEOUT, read_timeout: DEFAULT_HTTP_TIMEOUT
        )
        @id_token_verifier = id_token_verifier || IdTokenVerifier.new(client_id: client_id, http_client: @http)
        @token_store = token_store || OAuthTokenStore.new(repo: repo, token_cipher: token_cipher)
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

        begin
          claims = @id_token_verifier.verify!(token_data["id_token"], expected_nonce: expected_nonce)
          email = @allowlist_gate.authorize!(email: claims["email"], email_verified: claims["email_verified"])
          verify_scope!(token_data["scope"])
        rescue UnauthorizedEmailError, InsufficientScopeError, InvalidIdTokenError => e
          # Revoking also cuts off the parent's other devices, so a failed key download doesn't do it.
          revoked = !e.is_a?(JwksUnavailableError) && revoke(token_data["refresh_token"] || token_data["access_token"])
          # It ends the token saved earlier too. By then it is known whose this is.
          @token_store.forget(sub: claims.fetch("sub")) if revoked && e.is_a?(InsufficientScopeError)
          raise
        end
        sub = claims.fetch("sub")

        @token_store.persist(sub: sub, email: email, token_data: token_data)

        {
          sub: sub,
          email: email,
          access_token: token_data["access_token"],
          expires_in: token_data["expires_in"],
          scope: token_data["scope"],
          refresh_token_present: !blank_value?(token_data["refresh_token"])
        }
      end

      def refresh_access_token(sub:)
        stored = @token_store.decrypt_refresh_token(sub: sub)
        token_data = request_tokens(grant_type: "refresh_token", refresh_token: stored[:refresh_token])
        verify_scope!(token_data["scope"]) if token_data.key?("scope")

        @token_store.record_refreshed_token(sub: sub, email: stored[:email], token_data: token_data)

        {
          access_token: token_data["access_token"],
          expires_in: token_data["expires_in"],
          scope: token_data["scope"]
        }
      end

      def oauth_token_record(sub:)
        @token_store.oauth_token_record(sub: sub)
      end

      def refresh_token_present?(sub:)
        @token_store.refresh_token_present?(sub: sub)
      end

      def decrypt_refresh_token_if_present(sub:)
        @token_store.decrypt_refresh_token_if_present(sub: sub)
      end

      def revoke(token)
        return false if blank_value?(token)

        response = post_form(REVOKE_ENDPOINT, token: token)
        response.status == 200
      rescue Faraday::Error
        false
      end

      private

      def blank_value?(value)
        value.to_s.strip.empty?
      end

      def verify_state!(state, expected_state)
        return if Security::TokenCompare.secure_match?(state, expected_state)

        raise StateMismatchError, "OAuth state mismatch"
      end

      def verify_scope!(scope_str)
        granted = scope_str.to_s.split(/\s+/)
        return if granted.include?(CALENDAR_SCOPE)

        raise InsufficientScopeError, "Missing required scope: #{CALENDAR_SCOPE}"
      end

      def post_form(url, params)
        @http.post(
          url,
          URI.encode_www_form(params),
          { "Content-Type" => "application/x-www-form-urlencoded" }
        )
      end

      def request_tokens(params)
        response = post_form(TOKEN_ENDPOINT, params.merge(client_id: @client_id, client_secret: @client_secret))
        parsed = JSON.parse(response.body.to_s)
        raise OAuthError, "OAuth token endpoint returned unexpected response shape" unless parsed.is_a?(Hash)

        if response.status == 200
          access_token = parsed["access_token"]
          unless access_token.is_a?(String) && !blank_value?(access_token)
            raise OAuthError, "OAuth token endpoint response missing access_token"
          end

          return parsed
        end

        raise InvalidGrantError, "OAuth invalid_grant error" if parsed["error"] == "invalid_grant"

        raise OAuthError, "OAuth token request failed (#{response.status})"
      rescue Faraday::Error => e
        raise OAuthError, "OAuth token request failed: #{e.class}"
      rescue JSON::ParserError
        raise OAuthError, "OAuth token endpoint returned invalid JSON"
      end
    end
  end
end
