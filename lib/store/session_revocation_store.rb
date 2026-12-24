# frozen_string_literal: true

require_relative "collection_helpers"

module SchoolBell
  module Store
    class SessionRevocationStore
      include CollectionHelpers

      COLLECTION = "session_revocations"
      TTL_SECONDS = CollectionHelpers::WEEK_SECONDS
      CACHE_TTL_SECONDS = 5
      MAX_CACHE_ENTRIES = 100
      MAX_FETCH_ATTEMPTS = 3

      def initialize(client:, prefix:)
        super
        @cache = {}
        @epochs = Hash.new(0)
        @mutex = Mutex.new
      end

      def min_version(sub, now: Time.now.utc, fresh: false)
        key = sub.to_s
        if fresh
          expected_epoch = @mutex.synchronize { @epochs[key] }
        else
          cached, expected_epoch = read_cache_with_epoch(key, now)
          return cached unless cached.nil?
        end

        fetch_with_epoch_retry(key, now, expected_epoch)
      end

      def bump!(sub, now: Time.now.utc)
        key = sub.to_s
        doc_ref = col(COLLECTION).doc(key)
        next_version = @client.transaction do |tx|
          existing = tx.get(doc_ref)
          current = existing.exists? ? symbolize_keys(existing.data)[:min_version].to_i : 0
          # At least the clock time: Firestore deletes the record after a week,
          # and counting from 1 again would leave earlier sessions signed in.
          updated = [current + 1, now.to_i].max
          tx.set(doc_ref, { min_version: updated, updated_at: now, expires_at: now + TTL_SECONDS }, merge: true)
          updated
        end
        @mutex.synchronize do
          @epochs[key] += 1
          @cache.delete(key)
        end
        next_version
      end

      private

      # Bounded re-read (#109): if a same-process bump! lands mid-fetch,
      # the epoch-guarded cache write fails and the fetched snapshot may
      # be stale, so re-read (max MAX_FETCH_ATTEMPTS) instead of returning
      # the stale version. The last fetched version is returned uncached
      # if the epoch keeps changing.
      def fetch_with_epoch_retry(key, now, expected_epoch)
        version = 0
        MAX_FETCH_ATTEMPTS.times do
          version = fetch_record(COLLECTION, key) { |_id, data| symbolize_keys(data)[:min_version].to_i } || 0
          return version if write_cache(key, version, now, expected_epoch)

          expected_epoch = @mutex.synchronize { @epochs[key] }
        end
        version
      end

      def read_cache_with_epoch(key, now)
        @mutex.synchronize do
          entry = @cache[key]
          return [entry[:value], @epochs[key]] if entry && entry[:expires_at] > now

          [nil, @epochs[key]]
        end
      end

      def write_cache(key, value, now, expected_epoch)
        @mutex.synchronize do
          return false unless @epochs[key] == expected_epoch

          @cache.delete(key)
          @cache.shift while @cache.size >= MAX_CACHE_ENTRIES
          @cache[key] = { value: value, expires_at: now + CACHE_TTL_SECONDS }
          true
        end
      end
    end
  end
end
