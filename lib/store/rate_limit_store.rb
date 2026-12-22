# frozen_string_literal: true

require "digest"
require_relative "collection_helpers"

module SchoolBell
  module Store
    # Shared Rack::Attack cache store backed by Firestore.
    #
    # Counters and scanner bans must survive Cloud Run instance churn and
    # scale-to-zero, so they live in one prefixed collection instead of
    # per-process memory. Every document carries an `expires_at` (the
    # caller-supplied TTL, or a fallback TTL for permanent entries) so the
    # Firestore TTL policy can reclaim them.
    class RateLimitStore
      include CollectionHelpers

      COLLECTION = "rate_limits"
      FALLBACK_TTL_SECONDS = 7 * SECONDS_PER_DAY

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
      end

      def read(key)
        doc_ref = document_ref(key)
        snapshot = doc_ref.get
        return nil unless snapshot.exists?

        data = symbolize_keys(snapshot.data)
        # Expired entries read as absent. Do not delete here: a concurrent
        # rewrite could be lost, and the Firestore TTL policy reclaims the
        # document instead.
        return nil if expired?(data)

        data[:value]
      end

      def write(key, value, expires_in: nil)
        document_ref(key).set({ value: value, expires_at: expiry(expires_in) })
      end

      # Deliberate choice (#45, ADR-017 acceptance): increments stay
      # transactional read-modify-write so counts are exact and a live
      # entry's expiry is preserved. Concurrent increments on one hot
      # document (e.g. a cold page load's parallel static assets) may
      # contend and retry, but at this traffic scale that latency is
      # accepted. A bare FieldValue.increment is NOT a drop-in: it returns
      # nil/WriteResult, which Rack::Attack reads as uninitialized->1 and
      # would silently disable throttling.
      def increment(key, amount = 1, expires_in: nil)
        doc_ref = document_ref(key)
        @client.transaction do |tx|
          snapshot = tx.get(doc_ref)
          data = snapshot.exists? ? symbolize_keys(snapshot.data) : {}
          # Match MemoryStore: incrementing a live entry preserves its
          # expiry; only a new or expired entry gets a fresh one.
          if !snapshot.exists? || expired?(data)
            current = amount
            expires_at = expiry(expires_in)
          else
            current = data[:value].to_i + amount
            expires_at = data[:expires_at]
          end
          tx.set(doc_ref, { value: current, expires_at: expires_at }, merge: true)
          current
        end
      end

      def delete(key)
        document_ref(key).delete
      end

      def clear
        col(COLLECTION).get.each do |snapshot|
          col(COLLECTION).doc(snapshot.document_id).delete
        end
      end

      private

      def document_ref(key)
        col(COLLECTION).doc(Digest::SHA256.hexdigest(key.to_s))
      end

      def expiry(expires_in)
        Time.now.utc + (expires_in || FALLBACK_TTL_SECONDS)
      end

      def expired?(data)
        expires_at = data[:expires_at]
        !expires_at.nil? && expires_at <= Time.now.utc
      end
    end
  end
end
