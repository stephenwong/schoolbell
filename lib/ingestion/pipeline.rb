# frozen_string_literal: true

require "time"
require_relative "../errors/quota_errors"
require_relative "../extraction/open_router_client"
require_relative "../extraction/sanitizer"
require_relative "../store/collection_helpers"
require_relative "../term_calendar"
require_relative "deadline"
require_relative "html_extractor"
require_relative "image_picker"
require_relative "pipeline/failure_marking"
require_relative "pipeline/rescan_identity"
require_relative "pipeline/scan_lock"
require_relative "pipeline/sibling_reconciliation"
require_relative "pipeline_constants"
require_relative "quota_breaker"
require_relative "url_fetcher"

module SchoolBell
  module Ingestion
    class Pipeline
      include FailureMarking
      include RescanIdentity
      include ScanLock
      include SiblingReconciliation

      MAX_ERROR_REASON_LENGTH = 200
      IMAGE_FETCH_BUDGET_SECONDS = 15
      # Reading and the duplicate check stop this long before the deadline, to leave time to save.
      SAVE_RESERVE_SECONDS = 10
      CACHE_MAX_AGE_SECONDS = Store::CollectionHelpers::DATE_ANCHORED_TTL_DAYS *
                              Store::CollectionHelpers::SECONDS_PER_DAY

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(html_extractor:, url_fetcher:, extraction_client:, sanitizer:, repo:, model_name:,
                     duplicate_matcher:, logger: nil, clock: Deadline::DEFAULT_CLOCK)
        @html_extractor = html_extractor
        @url_fetcher = url_fetcher
        @extraction_client = extraction_client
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
        clicked_sha256 = normalize_previous_sha256(previous_sha256)
        pinned_sha256 = rescan_target(clicked_sha256, meta, source_url)
        # A pin to a different document must not serve the content-SHA cache
        # hit (that would return the wrong newsletter and skip reconciliation);
        # a pin equal to the content SHA is the keeper row itself, cacheable.
        skip_cache = pinned_sha256 && pinned_sha256 != sha256
        cached = skip_cache ? nil : cached_result(sha256, force_retry: force_retry)
        return cached if cached

        with_sha_lock(pinned_sha256 || sha256) do |lock|
          cached = skip_cache ? nil : cached_result(sha256, force_retry: force_retry)
          return cached if cached
          # A rescan that waited for another rescan of the same page shares its result.
          return lock[:result].merge(cached: true) if lock[:scanned_sha256] == sha256

          result = scan_page(meta, source_url, deadline, pinned_sha256: pinned_sha256,
                                                         other_issue: clicked_sha256 != pinned_sha256)
          lock.update(scanned_sha256: sha256, result: result)
          result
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

      def scan_page(meta, source_url, deadline, pinned_sha256:, other_issue:)
        saved = @repo.get_newsletter(pinned_sha256 || meta[:sha256])
        extract_and_persist(
          meta.merge(issue_date: printed_date(meta[:heading], saved)),
          source_url: other_issue ? link_to_save(saved, source_url) : source_url,
          deadline: deadline, previous_sha256: pinned_sha256,
          progress: save_progress(saved, other_issue: other_issue)
        )
      end

      def extract_and_persist(meta, deadline:, source_url:, previous_sha256:, progress:)
        effective_sha256 = previous_sha256 || meta[:sha256]
        images = fetch_candidate_images(meta[:image_urls], deadline)
        issue_date = meta[:issue_date]
        raw = @extraction_client.extract(meta[:text], images: images, issue_date: issue_date,
                                                      deadline: deadline.to_f - SAVE_RESERVE_SECONDS)
        sanitized = @sanitizer.sanitize(raw, issue_date: issue_date)
        persist_extracted(meta, sanitized, source_url, deadline, newsletter_sha256: effective_sha256,
                                                                 previous_sha256: previous_sha256,
                                                                 progress: progress)
      rescue *PERSIST_FAILURE_ERRORS => e
        mark_newsletter_failed(meta, source_url, e, effective_sha256) unless progress.keep_saved
        raise
      end

      def fetch_candidate_images(image_urls, deadline)
        image_deadline = deadline.bounded_by(IMAGE_FETCH_BUDGET_SECONDS)
        ImagePicker.pick(Array(image_urls)) do |img_url|
          fetch_single_image(img_url, image_deadline) unless image_deadline.expired?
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
      def persist_extracted(meta, sanitized, source_url, deadline, newsletter_sha256:, previous_sha256:,
                            progress:)
        sha256 = newsletter_sha256
        matched = @duplicate_matcher.match_all(
          events: sanitized["events"],
          routines: Array(sanitized["routines"]),
          existing_notices: @repo.list_notices(include_merged: true),
          existing_routines: @repo.list_routines,
          deadline: deadline.to_f - SAVE_RESERVE_SECONDS
        )
        log_dropped_items(matched[:dropped], sha256)
        source = { newsletter_sha256: sha256, issued_on: order_day(meta, sanitized["newsletter_date"]) }
        notices = save_items(matched[:events], deadline, progress) do |entry|
          event = from_newsletter(entry[:event], source)
          save_event(entry, event, matched[:events])
        end
        routines = save_items(matched[:routines], deadline, progress) do |entry|
          @repo.upsert_routine(entry[:fingerprint], entry[:routine].merge(source.compact))
        end.compact
        # The final newsletter save is deliberately not deadline-guarded:
        # complete data beats a marked-failed partial ingest.
        progress.keep_saved = false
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
        mark_newsletter_failed(meta, source_url, e, sha256) unless progress.keep_saved
        raise
      end

      def normalize_previous_sha256(value)
        text = value.to_s.strip
        text.empty? ? nil : text
      end

      def save_items(entries, deadline, progress)
        Array(entries).map do |entry|
          check_persist_deadline!(deadline)
          progress.keep_saved = false
          yield entry
        end
      end

      # What a newsletter says about an event itself counts before what it says about
      # one that was merged into it.
      def save_event(entry, event, entries)
        return @repo.upsert_notice(entry[:fingerprint], event) unless entry[:merged_id]

        own = entries.find { |other| other[:fingerprint] == entry[:fingerprint] && !other[:merged_id] }
        @repo.fill_notice_blanks(entry[:merged_id], event, own: own ? own[:event] : {})
      end

      # Each mention names its newsletter too, for "Mentioned in N places".
      def from_newsletter(event, source)
        mentions = Array(event["mentions"]).map { |mention| mention.merge(source.slice(:newsletter_sha256)) }
        event.merge("mentions" => mentions, **source)
      end

      # The date the model found only counts when the heading can't put the issue in order.
      # A date still to come, like an event in the heading, counts as today, so that the
      # next issue can correct this one.
      def order_day(meta, newsletter_date)
        issued_on = TermCalendar.order_date(printed: meta[:issue_date], heading: meta[:heading])&.iso8601
        issued_on ||= newsletter_date
        issued_on && [issued_on, Date.today.iso8601].min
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

      def save_newsletter_record(meta, source_url, status:, newsletter_sha256: nil, **extra)
        @repo.save_newsletter(
          newsletter_sha256 || meta[:sha256],
          source_url: source_url, char_count: meta[:char_count], byte_size: meta[:byte_size],
          model_used: @model_name, status: status, parsed_at: Time.now.utc,
          newsletter_heading: meta[:heading],
          newsletter_heading_date: meta[:issue_date],
          **extra
        )
      end
    end
  end
end
