# frozen_string_literal: true

require_relative "../errors/quota_errors"
require_relative "../extraction/gemini_client"
require_relative "../extraction/sanitizer"
require_relative "heading_date_parser"
require_relative "html_extractor"
require_relative "quota_breaker"
require_relative "url_fetcher"

module SchoolBell
  module Ingestion
    class Pipeline
      MAX_ERROR_REASON_LENGTH = 200
      IMAGE_FETCH_BUDGET_SECONDS = 15
      INGESTION_BUDGET_SECONDS = 50
      PERSIST_FAILURE_ERRORS = [
        QuotaErrors::QuotaError, Extraction::ExtractionError, Extraction::SanitizationError
      ].freeze

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(html_extractor:, url_fetcher:, gemini_client:, sanitizer:, repo:, model_name:,
                     duplicate_matcher:, logger: nil)
        @html_extractor = html_extractor
        @url_fetcher = url_fetcher
        @gemini_client = gemini_client
        @sanitizer = sanitizer
        @repo = repo
        @model_name = model_name
        @duplicate_matcher = duplicate_matcher
        @logger = logger
      end

      def ingest(html_bytes, source_url: nil, force_retry: false, deadline: nil)
        meta = @html_extractor.extract!(html_bytes, source_url: source_url)
        sha256 = meta[:sha256]
        existing = @repo.get_newsletter(sha256)
        if existing && existing[:status] == "ok" && !force_retry
          return {
            cached: true,
            newsletter: existing,
            notices: @repo.list_notices(newsletter_sha256: sha256),
            routines: @repo.list_routines(newsletter_sha256: sha256)
          }
        end

        deadline ||= monotonic_now + INGESTION_BUDGET_SECONDS
        extract_and_persist(meta, source_url: source_url, deadline: deadline)
      end

      private

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def bounded_deadline(deadline, budget_seconds)
        [deadline, monotonic_now + budget_seconds].min
      end

      def extract_and_persist(meta, deadline:, source_url: nil)
        images = fetch_candidate_images(meta[:image_urls], deadline)
        raw = @gemini_client.extract(meta[:text], images: images, deadline: deadline)
        sanitized = @sanitizer.sanitize(raw)
        persist_extracted(meta, sanitized, source_url, deadline)
      rescue *PERSIST_FAILURE_ERRORS => e
        mark_newsletter_failed(meta, source_url, e)
        raise
      end

      def fetch_candidate_images(image_urls, deadline)
        image_deadline = bounded_deadline(deadline, IMAGE_FETCH_BUDGET_SECONDS)
        Array(image_urls).each_with_object([]) do |img_url, images|
          break images if monotonic_now >= image_deadline

          img = fetch_single_image(img_url, image_deadline)
          images << img if img
        end
      end

      def fetch_single_image(img_url, deadline)
        @url_fetcher.fetch_image(img_url, deadline: deadline)
      rescue UrlFetchError
        nil
      end

      def persist_extracted(meta, sanitized, source_url, deadline)
        sha256 = meta[:sha256]
        matched = @duplicate_matcher.match_all(
          events: sanitized["events"],
          routines: Array(sanitized["routines"]),
          existing_notices: @repo.list_notices(include_merged: true),
          existing_routines: @repo.list_routines,
          deadline: deadline
        )
        log_dropped_items(matched[:dropped], sha256)
        notices = Array(matched[:events]).map do |entry|
          @repo.upsert_notice(entry[:fingerprint], entry[:event].merge(newsletter_sha256: sha256))
        end
        routines = Array(matched[:routines]).map do |entry|
          @repo.upsert_routine(entry[:fingerprint], entry[:routine].merge(newsletter_sha256: sha256))
        end
        newsletter = save_newsletter_record(
          meta, source_url, status: "ok",
                            newsletter_title: sanitized["newsletter_title"],
                            newsletter_date: sanitized["newsletter_date"], error_reason: nil
        )
        { cached: false, newsletter: newsletter, notices: notices, routines: routines }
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
      end

      def mark_newsletter_failed(meta, source_url, err)
        save_newsletter_record(
          meta, source_url, status: "failed", error_reason: err.message.slice(0, MAX_ERROR_REASON_LENGTH)
        )
      end

      def save_newsletter_record(meta, source_url, status:, **extra)
        parsed_at = Time.now.utc
        @repo.save_newsletter(
          meta[:sha256],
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
