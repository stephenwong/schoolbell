# frozen_string_literal: true

module SchoolBell
  module Ingestion
    class Pipeline
      # Lets one scan of a page finish before the next one starts.
      module ScanLock
        private

        # Interim in-process guard (#49) for concurrent same-SHA ingests: the
        # refcounted registry serializes post-SHA work per process and the
        # double-checked cache re-read inside the lock lets a waiter reuse
        # the winner's result instead of re-extracting. Residual window:
        # separate Cloud Run instances still race across processes — the
        # complete fix needs a Firestore claim/lease; the atomic quota cap
        # bounds the wasted-extraction cost meanwhile.
        def with_sha_lock(sha256)
          lock = acquire_sha_lock(sha256)
          begin
            lock[:mutex].synchronize { yield lock }
          ensure
            release_sha_lock(sha256, lock)
          end
        end

        def acquire_sha_lock(sha256)
          @sha_locks_guard.synchronize do
            entry = (@sha_locks[sha256] ||= { mutex: Mutex.new, refs: 0 })
            entry[:refs] += 1
            entry
          end
        end

        def release_sha_lock(sha256, lock)
          @sha_locks_guard.synchronize do
            lock[:refs] -= 1
            @sha_locks.delete(sha256) if lock[:refs] <= 0
          end
        end
      end
    end
  end
end
