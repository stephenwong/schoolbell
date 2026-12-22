# frozen_string_literal: true

require_relative "collection_helpers"

module SchoolBell
  module Store
    class OAuthTokenCollection
      include CollectionHelpers

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def get(sub)
        fetch_record("oauth_tokens", sub) { |id, data| normalize(id, data) }
      end

      def upsert(sub:, email:, encrypted_refresh_token: nil, **attrs)
        doc_ref = col("oauth_tokens").doc(sub.to_s)
        now = Time.now.utc

        @client.transaction do |tx|
          existing = tx.get(doc_ref)
          # Never create a refresh-less shell: a nil-token upsert landing
          # after disconnect deleted the record must not resurrect it.
          next nil if !existing.exists? && encrypted_refresh_token.nil?

          existing_data = existing.exists? ? symbolize_keys(existing.data) : {}

          refresh_token = encrypted_refresh_token || existing_data[:encrypted_refresh_token]
          payload = {
            sub: sub.to_s, email: email.to_s, encrypted_refresh_token: refresh_token,
            expires_at: attrs[:expires_at], scope: attrs[:scope], updated_at: now
          }.compact

          tx.set(doc_ref, payload, merge: true)
          normalize(sub.to_s, existing_data.merge(payload))
        end
      end

      def delete(sub)
        col("oauth_tokens").doc(sub.to_s).delete
      end

      def normalize(id, raw)
        data = symbolize_keys(raw)
        {
          sub: id,
          email: data[:email],
          encrypted_refresh_token: data[:encrypted_refresh_token],
          expires_at: data[:expires_at],
          scope: data[:scope],
          updated_at: data[:updated_at]
        }
      end
    end
  end
end
