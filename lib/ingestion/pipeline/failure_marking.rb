# frozen_string_literal: true

module SchoolBell
  module Ingestion
    class Pipeline
      # Records that a newsletter couldn't be read or saved.
      module FailureMarking
        # Whether a failure should leave the newsletter's saved copy as it is.
        # Turned off just before the first write.
        SaveProgress = Struct.new(:keep_saved, keyword_init: true)

        private

        # When the user clicked a different newsletter, a good copy of this one
        # stays as it is unless saving new items to it stops part-way (ADR-026).
        def save_progress(sha256, other_issue:)
          SaveProgress.new(keep_saved: other_issue && @repo.get_newsletter(sha256)&.fetch(:status) == "ok")
        end

        # Best-effort (#47): a failure to mark failed (typically the same
        # Firestore outage behind the original error) must never mask it.
        def mark_newsletter_failed(meta, source_url, err, newsletter_sha256 = nil)
          save_newsletter_record(
            meta, source_url, status: "failed", newsletter_sha256: newsletter_sha256,
                              error_reason: err.message.slice(0, MAX_ERROR_REASON_LENGTH)
          )
        rescue StandardError => e
          log_mark_failed_failure(meta, err, e, newsletter_sha256)
          nil
        end

        def log_mark_failed_failure(meta, err, secondary, newsletter_sha256 = nil)
          @logger&.warn(
            event: "newsletter_mark_failed_failed",
            message: "Failed to mark newsletter failed",
            error_class: secondary.class.name,
            original_error_class: err.class.name,
            newsletter_sha256: newsletter_sha256 || meta[:sha256]
          )
        rescue StandardError
          nil
        end
      end
    end
  end
end
