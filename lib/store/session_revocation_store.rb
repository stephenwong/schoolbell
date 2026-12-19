# frozen_string_literal: true

require_relative "collection_helpers"

module SchoolBell
  module Store
    class SessionRevocationStore
      include CollectionHelpers

      COLLECTION = "session_revocations"
      TTL_SECONDS = 7 * 86_400
      CACHE_TTL_SECONDS = 5
      MAX_CACHE_ENTRIES = 100

      def initialize(client:, prefix:)
        @client = client
        @prefix = prefix
        @cache = {}
        @mutex = Mutex.new
      end

      def min_version(sub, now: Time.now.utc)
        key = sub.to_s
        cached = read_cache(key, now)
        return cached unless cached.nil?

        version = fetch_record(COLLECTION, key) { |_id, data| symbolize_keys(data)[:min_version].to_i } || 0
        write_cache(key, version, now)
        version
      end

      def bump!(sub, now: Time.now.utc)
        key = sub.to_s
        doc_ref = col(COLLECTION).doc(key)
        next_version = @client.transaction do |tx|
          existing = tx.get(doc_ref)
          current = existing.exists? ? symbolize_keys(existing.data)[:min_version].to_i : 0
          updated = current + 1
          tx.set(doc_ref, { min_version: updated, updated_at: now, expires_at: now + TTL_SECONDS }, merge: true)
          updated
        end
        @mutex.synchronize { @cache.delete(key) }
        next_version
      end

      private

      def read_cache(key, now)
        @mutex.synchronize do
          entry = @cache[key]
          return nil unless entry && entry[:expires_at] > now

          entry[:value]
        end
      end

      def write_cache(key, value, now)
        @mutex.synchronize do
          @cache.delete(key)
          @cache.shift while @cache.size >= MAX_CACHE_ENTRIES
          @cache[key] = { value: value, expires_at: now + CACHE_TTL_SECONDS }
        end
      end
    end
  end
end
