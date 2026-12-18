# frozen_string_literal: true

require "json"
require "securerandom"
require "google/apis/calendar_v3"
require_relative "config"
require_relative "security/headers"
require_relative "security/log_redactor"
require_relative "security/rate_limiter"
require_relative "auth/token_cipher"
require_relative "auth/allowlist_gate"
require_relative "auth/google_oauth"
require_relative "store/firestore_repo"
require_relative "ingestion/url_fetcher"
require_relative "ingestion/pdf_validator"
require_relative "ingestion/quota_breaker"
require_relative "extraction/gemini_client"
require_relative "extraction/sanitizer"
require_relative "calendar/deduper"
require_relative "calendar/sync_service"

module SchoolBell
  module AppHelpers
    MAX_UPLOAD_BYTES = 10 * 1024 * 1024
    SAMPLE_JSON_PATH = File.expand_path("../public/sample_extracted.json", __dir__)
    TRUTHY_VALUES = %w[1 true].freeze

    def load_demo_events
      raw = JSON.parse(File.read(SAMPLE_JSON_PATH))
      Array(raw["events"]).each_with_index.map do |ev, idx|
        {
          id: "demo-#{idx + 1}", title: ev["title"], start_date: ev["start_date"], end_date: ev["end_date"],
          start_time: ev["start_time"], end_time: ev["end_time"], all_day: ev["all_day"] == true,
          year_groups: Array(ev["year_groups"]), location: ev["location"],
          action_required: ev["action_required"] == true, deadline: ev["deadline"],
          confidence: ev["confidence"].to_f, needs_review: ev["confidence"].to_f < 0.7,
          source_quote: ev["source_quote"], page_number: ev["page_number"], status: "pending"
        }
      end
    end

    def read_bounded_upload(tempfile)
      return nil unless tempfile

      buf = +""
      while (chunk = tempfile.read(65_536))
        buf << chunk
        raise Ingestion::PdfValidationError, "PDF exceeds 10 MiB limit" if buf.bytesize > MAX_UPLOAD_BYTES
      end
      buf
    end

    def ingest_pdf_bytes(pdf_bytes, source_url: nil, force_retry: false)
      meta = deps[:pdf_validator].validate!(pdf_bytes)
      sha256 = meta[:sha256]
      existing = deps[:repo].get_newsletter(sha256)
      if existing && existing[:status] == "ok" && !force_retry
        return { cached: true, newsletter: existing, notices: deps[:repo].list_notices(newsletter_sha256: sha256) }
      end

      extract_and_persist(pdf_bytes, meta, source_url: source_url)
    end

    def extract_and_persist(pdf_bytes, meta, source_url: nil)
      raw = deps[:gemini_client].extract(pdf_bytes)
      sanitized = deps[:sanitizer].sanitize(raw)
      persist_extracted(meta, sanitized, source_url)
    rescue Ingestion::QuotaError, Extraction::ExtractionError, Extraction::SanitizationError => e
      mark_newsletter_failed(meta, source_url, e)
      raise
    end

    def persist_extracted(meta, sanitized, source_url)
      sha256 = meta[:sha256]
      newsletter = deps[:repo].save_newsletter(
        sha256,
        source_url: source_url, newsletter_title: sanitized["newsletter_title"],
        page_count: meta[:page_count], byte_size: meta[:byte_size],
        model_used: deps[:config].gemini_model, status: "ok", error_reason: nil, parsed_at: Time.now.utc
      )
      notices = sanitized["events"].map do |ev|
        fp = Calendar::Deduper.fingerprint(ev)
        deps[:repo].upsert_notice(fp, ev.merge(newsletter_sha256: sha256, status: "pending", sync_status: "unsynced"))
      end
      { cached: false, newsletter: newsletter, notices: notices }
    end

    def mark_newsletter_failed(meta, source_url, err)
      deps[:repo].save_newsletter(
        meta[:sha256],
        source_url: source_url, page_count: meta[:page_count], byte_size: meta[:byte_size],
        model_used: deps[:config].gemini_model, status: "failed",
        error_reason: err.message.slice(0, 200), parsed_at: Time.now.utc
      )
    end

    def build_sync_service_for(sub)
      refreshed = deps[:oauth].refresh_access_token(sub: sub)
      deps[:sync_service_factory].call(refreshed[:access_token])
    end

    def sanitize_notice_params(params)
      {
        "title" => params["title"].to_s.strip,
        "start_date" => params["start_date"].to_s.strip,
        "end_date" => empty_to_nil(params["end_date"]),
        "start_time" => empty_to_nil(params["start_time"]),
        "end_time" => empty_to_nil(params["end_time"]),
        "all_day" => TRUTHY_VALUES.include?(params["all_day"]),
        "year_groups" => params["year_groups"].to_s.split(",").map(&:strip).reject(&:empty?),
        "location" => empty_to_nil(params["location"]),
        "action_required" => TRUTHY_VALUES.include?(params["action_required"]),
        "deadline" => empty_to_nil(params["deadline"])
      }
    end

    def empty_to_nil(val)
      str = val.to_s.strip
      str.empty? ? nil : str
    end
  end
end
