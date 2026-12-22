# frozen_string_literal: true

require "time"
require_relative "../errors/quota_errors"
require_relative "../extraction/gemini_client"
require_relative "../extraction/sanitizer"
require_relative "../store/collection_helpers"
require_relative "../term_calendar"
require_relative "deadline"
require_relative "heading_date_parser"
require_relative "html_extractor"
require_relative "pipeline_constants"
require_relative "quota_breaker"
require_relative "url_fetcher"

module SchoolBell
  module Ingestion
    class Pipeline # rubocop:disable Metrics/ClassLength
      MAX_ERROR_REASON_LENGTH = 200
      IMAGE_FETCH_BUDGET_SECONDS = 15
      CACHE_MAX_AGE_SECONDS = Store::CollectionHelpers::DATE_ANCHORED_TTL_DAYS *
                              Store::CollectionHelpers::SECONDS_PER_DAY

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(html_extractor:, url_fetcher:, gemini_client:, sanitizer:, repo:, model_name:,
                     duplicate_matcher:, logger: nil, clock: Deadline::DEFAULT_CLOCK)
        @html_extractor = html_extractor
        @url_fetcher = url_fetcher
        @gemini_client = gemini_client
        @sanitizer = sanitizer
        @repo = repo
        @model_name = model_name
        @duplicate_matcher = duplicate_matcher
        @logger = logger
        @clock = clock
        @sha_locks = {}
        @sha_locks_guard = Mutex.new
      end

      # rubocop:disable-next Metrics/ParameterLists
      def ingest(html_bytes, source_url: nil, final_url: nil, force_retry: false, deadline: nil,
                 previous_sha256: nil)
        # Single budget origin: minted before extraction and the SHA-lock
        # wait, so a lock waiter's time inside the lock consumes its budget
        # instead of receiving a fresh budget after the winner finishes.
        deadline = Deadline.coerce(deadline, clock: @clock) ||
                   Deadline.after(INGESTION_BUDGET_SECONDS, clock: @clock)
        meta = @html_extractor.extract!(html_bytes, source_url: final_url || source_url)
        sha256 = meta[:sha256]
        pinned_sha256 = normalize_previous_sha256(previous_sha256)
        # A pin to a different document must not serve the content-SHA cache
        # hit (that would return the wrong newsletter and skip reconciliation);
        # a pin equal to the content SHA is the keeper row itself, cacheable.
        skip_cache = pinned_sha256 && pinned_sha256 != sha256
        cached = skip_cache ? nil : cached_result(sha256, force_retry: force_retry)
        return cached if cached

        with_sha_lock(pinned_sha256 || sha256) do
          cached = skip_cache ? nil : cached_result(sha256, force_retry: force_retry)
          return cached if cached

          extract_and_persist(meta, source_url: source_url, deadline: deadline,
                                    previous_sha256: pinned_sha256)
        end
      end

      private

      def cached_result(sha256, force_retry:)
        return nil if force_retry

        existing = @repo.get_newsletter(sha256)
        return nil unless existing && existing[:status] == "ok"

        notices = @repo.list_notices(newsletter_sha256: sha256)
        routines = @repo.list_routines(newsletter_sha256: sha256)
        return nil if stale_empty_cache?(existing, notices, routines, sha256)

        { cached: true, newsletter: existing, notices: notices, routines: routines }
      end

      # An ok newsletter older than the notice/routine retention window
      # whose items have all expired would otherwise serve a silent empty
      # cache hit forever. Merged survivors still count as present, and a
      # recent legitimately-empty newsletter stays cached.
      def stale_empty_cache?(existing, notices, routines, sha256)
        return false unless notices.empty? && routines.empty? && stale_cache?(existing)

        @repo.list_notices(newsletter_sha256: sha256, include_merged: true).empty?
      end

      def stale_cache?(existing)
        parsed_at = cache_parsed_at(existing[:parsed_at])
        return true if parsed_at.nil?

        (Time.now.utc - parsed_at) > CACHE_MAX_AGE_SECONDS
      end

      def cache_parsed_at(value)
        return value if value.is_a?(Time)
        return Time.parse(value) if value.is_a?(String) && !value.strip.empty?
        return value.to_time if value.respond_to?(:to_time)

        nil
      rescue StandardError
        nil
      end

      # Interim in-process guard (#49) for concurrent same-SHA ingests: the
      # refcounted registry serializes post-SHA work per process and the
      # double-checked cache re-read inside the lock lets a waiter reuse
      # the winner's result instead of re-extracting. Residual window:
      # separate Cloud Run instances still race across processes — the
      # complete fix needs a Firestore claim/lease; the atomic quota cap
      # bounds the wasted-extraction cost meanwhile.
      def with_sha_lock(sha256, &)
        lock = acquire_sha_lock(sha256)
        begin
          lock.synchronize(&)
        ensure
          release_sha_lock(sha256, lock)
        end
      end

      def acquire_sha_lock(sha256)
        @sha_locks_guard.synchronize do
          entry = (@sha_locks[sha256] ||= { mutex: Mutex.new, refs: 0 })
          entry[:refs] += 1
          entry[:mutex]
        end
      end

      def release_sha_lock(sha256, lock)
        @sha_locks_guard.synchronize do
          entry = @sha_locks[sha256]
          next unless entry && entry[:mutex].equal?(lock)

          entry[:refs] -= 1
          @sha_locks.delete(sha256) if entry[:refs] <= 0
        end
      end

      def extract_and_persist(meta, deadline:, source_url: nil, previous_sha256: nil)
        effective_sha256 = previous_sha256 || meta[:sha256]
        images = fetch_candidate_images(meta[:image_urls], deadline)
        raw = @gemini_client.extract(meta[:text], images: images, deadline: deadline.to_f)
        sanitized = @sanitizer.sanitize(raw)
        persist_extracted(meta, sanitized, source_url, deadline, newsletter_sha256: effective_sha256,
                                                                 previous_sha256: previous_sha256)
      rescue *PERSIST_FAILURE_ERRORS => e
        mark_newsletter_failed(meta, source_url, e, effective_sha256)
        raise
      end

      def fetch_candidate_images(image_urls, deadline)
        image_deadline = deadline.bounded_by(IMAGE_FETCH_BUDGET_SECONDS)
        Array(image_urls).each_with_object([]) do |img_url, images|
          break images if image_deadline.expired?

          img = fetch_single_image(img_url, image_deadline)
          images << img if img
        end
      end

      def fetch_single_image(img_url, deadline)
        @url_fetcher.fetch_image(img_url, deadline: deadline.to_f)
      rescue UrlFetchError
        nil
      end

      # Persist-stage rescue (#3): a mid-persist failure must not leave a
      # half-ingested newsletter unmarked. Errors already in
      # PERSIST_FAILURE_ERRORS are re-raised untouched for the outer rescue
      # in extract_and_persist to mark once; every other StandardError is
      # marked failed here (best-effort) and re-raised. The list itself is
      # deliberately not widened.
      # rubocop:disable-next Metrics/AbcSize
      # rubocop:disable-next Metrics/ParameterLists
      def persist_extracted(meta, sanitized, source_url, deadline, newsletter_sha256:, previous_sha256:)
        sha256 = newsletter_sha256
        matched = @duplicate_matcher.match_all(
          events: sanitized["events"],
          routines: Array(sanitized["routines"]),
          existing_notices: @repo.list_notices(include_merged: true),
          existing_routines: @repo.list_routines,
          deadline: deadline.to_f
        )
        log_dropped_items(matched[:dropped], sha256)
        notices = Array(matched[:events]).map do |entry|
          check_persist_deadline!(deadline)
          @repo.upsert_notice(entry[:fingerprint], entry[:event].merge(newsletter_sha256: sha256))
        end
        routines = Array(matched[:routines]).map do |entry|
          check_persist_deadline!(deadline)
          @repo.upsert_routine(entry[:fingerprint], entry[:routine].merge(newsletter_sha256: sha256))
        end
        # The final newsletter save is deliberately not deadline-guarded:
        # complete data beats a marked-failed partial ingest.
        newsletter = save_newsletter_record(
          meta, source_url, status: "ok", newsletter_sha256: sha256,
                            newsletter_title: sanitized["newsletter_title"],
                            newsletter_date: sanitized["newsletter_date"], error_reason: nil
        )
        reconcile_after_persist(newsletter, deadline) if previous_sha256
        { cached: false, newsletter: newsletter, notices: notices, routines: routines }
      rescue *PERSIST_FAILURE_ERRORS
        raise
      rescue StandardError => e
        mark_newsletter_failed(meta, source_url, e, sha256)
        raise
      end

      # BL-025: after a successful pinned rescan, fold same-source/same-week
      # sibling newsletter documents (orphans minted when the page text
      # changed between scans) into the keeper: re-point their items, then
      # delete the sibling record. Best-effort and idempotent — failures are
      # logged here so they can never flip the ok keeper to failed via the
      # persist rescues above; a re-clicked Rescan converges.
      def reconcile_after_persist(keeper, deadline)
        reconcile_duplicate_siblings(keeper, deadline)
      rescue StandardError => e
        log_reconcile_failed(keeper, e)
      end

      # Best-effort like log_mark_failed_failure: a logger failure here must
      # never propagate into persist_extracted's rescues and flip the ok
      # keeper to failed.
      def log_reconcile_failed(keeper, err)
        @logger&.warn(
          event: "newsletter_duplicate_reconcile_failed",
          keeper_sha256: keeper[:sha256].to_s,
          error_class: err.class.name,
          message: err.message
        )
      rescue StandardError
        nil
      end

      def reconcile_duplicate_siblings(keeper, deadline)
        keeper_sha = keeper[:sha256].to_s
        keeper_url = keeper[:source_url].to_s.strip
        keeper_week = TermCalendar.newsletter_week_key(keeper)
        return unless keeper[:status].to_s == "ok" && !keeper_sha.empty? && !keeper_url.empty? && keeper_week

        return if skip_reconcile_for_deadline?(keeper_sha, deadline)

        @repo.list_newsletters.each do |sibling|
          next unless duplicate_sibling?(sibling, keeper_sha, keeper_url, keeper_week)
          break if skip_reconcile_for_deadline?(keeper_sha, deadline)

          reconcile_sibling(sibling, keeper_sha)
        end
      end

      def duplicate_sibling?(newsletter, keeper_sha, keeper_url, keeper_week)
        return false if newsletter[:sha256].to_s == keeper_sha
        return false unless newsletter[:status].to_s == "ok"
        return false unless newsletter[:source_url].to_s.strip == keeper_url

        TermCalendar.newsletter_week_key(newsletter) == keeper_week
      end

      def reconcile_sibling(sibling, keeper_sha)
        sibling_sha = sibling[:sha256].to_s
        notices_moved = @repo.reassign_notice_newsletter_sha256(from_sha256: sibling_sha, to_sha256: keeper_sha)
        routines_moved = @repo.reassign_routine_newsletter_sha256(from_sha256: sibling_sha, to_sha256: keeper_sha)
        @repo.delete_newsletter(sibling_sha)
        @logger&.info(
          event: "newsletter_duplicate_reconciled",
          message: "Re-pointed duplicate newsletter items to keeper and deleted sibling",
          keeper_sha256: keeper_sha,
          sibling_sha256: sibling_sha,
          notices_moved: notices_moved,
          routines_moved: routines_moved
        )
      end

      def skip_reconcile_for_deadline?(keeper_sha, deadline)
        return false unless deadline&.expired?

        @logger&.info(
          event: "newsletter_duplicate_reconcile_skipped",
          message: "Skipped duplicate newsletter reconciliation at ingestion deadline",
          keeper_sha256: keeper_sha,
          reason: "deadline_expired"
        )
        true
      end

      def normalize_previous_sha256(value)
        text = value.to_s.strip
        text.empty? ? nil : text
      end

      def check_persist_deadline!(deadline)
        return unless deadline.expired?

        raise Extraction::ExtractionError, "Newsletter ingestion exceeded total time budget"
      end

      def log_dropped_items(dropped, sha256)
        return unless @logger

        Array(dropped).each do |item|
          @logger.info(
            event: "ingestion_item_dropped",
            message: "Auto-dropped extracted #{item[:kind]} (#{item[:reason]})",
            kind: item[:kind],
            title: item[:title],
            reason: item[:reason],
            score: item[:score],
            matched_fingerprint: item[:matched_fingerprint],
            newsletter_sha256: sha256
          )
        end
      rescue StandardError
        nil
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

      def save_newsletter_record(meta, source_url, status:, newsletter_sha256: nil, **extra)
        parsed_at = Time.now.utc
        @repo.save_newsletter(
          newsletter_sha256 || meta[:sha256],
          source_url: source_url, char_count: meta[:char_count], byte_size: meta[:byte_size],
          model_used: @model_name, status: status, parsed_at: parsed_at,
          newsletter_heading: meta[:heading],
          newsletter_heading_date: HeadingDateParser.parse(
            meta[:heading], reference_date: parsed_at.getlocal.to_date
          ),
          **extra
        )
      end
    end
  end
end
