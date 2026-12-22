# frozen_string_literal: true

require "google/cloud/errors"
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
        encrypted_refresh = raw_refresh.to_s.empty? ? nil : @token_cipher.encrypt(raw_refresh, sub: sub)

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
        rescue Google::Cloud::Error => e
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

      def update_access_token(sub:, email:, token_data:)
        return unless @repo

        store_token_record(sub: sub, email: email, token_data: token_data)
      rescue Google::Cloud::Error
        # Metadata upsert is best-effort on refresh: the access token already
        # obtained from Google remains usable for this request.
        nil
      end

      private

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
