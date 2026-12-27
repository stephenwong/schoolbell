# frozen_string_literal: true

require_relative "../store/firestore_rest_client"
require_relative "errors"

module SchoolBell
  module Auth
    class OAuthTokenStore
      def initialize(repo: nil, token_cipher: nil)
        @repo = repo
        @token_cipher = token_cipher
      end

      def persist(sub:, email:, token_data:)
        return unless @repo && @token_cipher

        raw_refresh = token_data["refresh_token"]
        encrypted_refresh = blank_value?(raw_refresh) ? nil : @token_cipher.encrypt(raw_refresh, sub: sub)

        store_token_record(
          sub: sub,
          email: email,
          token_data: token_data,
          encrypted_refresh_token: encrypted_refresh
        )
      end

      def decrypt_refresh_token(sub:)
        begin
          record = @repo&.get_oauth_token(sub)
        rescue Store::FirestoreRestClient::Error => e
          raise OAuthError, "Failed to load stored refresh token: #{e.class}"
        end
        encrypted = record&.dig(:encrypted_refresh_token)
        raise InvalidGrantError, "No stored refresh token for user" unless encrypted
        raise OAuthError, "Token cipher not configured" unless @token_cipher

        {
          refresh_token: @token_cipher.decrypt(encrypted, sub: sub),
          email: record[:email]
        }
      end

      # Raw record for the settings view's connected badge, preserving its
      # exact semantics (record present AND encrypted value non-empty):
      # refresh_token_present? diverges there for an empty-string token.
      # Load failures propagate raw, as with the presence queries below.
      def oauth_token_record(sub:)
        @repo&.get_oauth_token(sub)
      end

      # Load failures propagate raw from both presence queries below: the
      # callback reconsent probe and disconnect keep their existing 500s
      # instead of being reclassified as OAuthError 403s.
      def refresh_token_present?(sub:)
        record = @repo&.get_oauth_token(sub)

        !record&.dig(:encrypted_refresh_token).nil?
      end

      def decrypt_refresh_token_if_present(sub:)
        record = @repo&.get_oauth_token(sub)
        encrypted = record&.dig(:encrypted_refresh_token)
        return nil unless encrypted
        raise OAuthError, "Token cipher not configured" unless @token_cipher

        @token_cipher.decrypt(encrypted, sub: sub)
      end

      def record_refreshed_token(sub:, email:, token_data:)
        if blank_value?(token_data["refresh_token"])
          return unless @repo

          store_token_record(sub: sub, email: email, token_data: token_data)
        else
          persist(sub: sub, email: email, token_data: token_data)
        end
      rescue Store::FirestoreRestClient::Error
        # Best-effort on refresh: the access token already obtained from
        # Google remains usable for this request. Encrypt ArgumentError
        # (not a Google error) still propagates from persist.
        nil
      end

      # Best effort, for a token that Google no longer accepts. The next use of one
      # that is left behind asks the parent to reconnect.
      def forget(sub:)
        @repo&.delete_oauth_token(sub)
      rescue Store::FirestoreRestClient::Error
        nil
      end

      private

      def blank_value?(value)
        value.to_s.strip.empty?
      end

      def store_token_record(sub:, email:, token_data:, encrypted_refresh_token: nil)
        @repo.upsert_oauth_token(
          sub: sub,
          email: email,
          encrypted_refresh_token: encrypted_refresh_token,
          expires_at: compute_expires_at(token_data["expires_in"]),
          scope: token_data["scope"]
        )
      end

      def compute_expires_at(expires_in)
        return nil unless expires_in

        Time.now.utc + Integer(expires_in)
      rescue ArgumentError, TypeError, FloatDomainError, RangeError # rubocop:disable Lint/ShadowedException
        nil
      end
    end
  end
end
