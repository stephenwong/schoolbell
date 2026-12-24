# frozen_string_literal: true

require_relative "../app_helpers"
require_relative "../ingestion/pipeline_constants"
require_relative "../view_helpers"
require_relative "route_params"
require_relative "route_responses"

module SchoolBell
  module AdminNewslettersHandlers
    include RouteParams
    include RouteResponses
    include ViewHelpers

    DEFAULT_ACTION_ERROR_PREFIX = "Couldn't scan newsletter"
    INGESTION_ERRORS = [
      Ingestion::UrlFetchError, Ingestion::HtmlExtractionError, *Ingestion::Pipeline::PERSIST_FAILURE_ERRORS
    ].freeze

    ACTION_ERROR_PREFIXES = {
      "fetch" => DEFAULT_ACTION_ERROR_PREFIX,
      "retry" => "Retry failed",
      "rescan" => "Rescan failed"
    }.freeze

    private

    def handle_admin_newsletters(req)
      @demo_mode = false
      req.is { req.get { render_newsletters_view } }
      req.post("fetch") { handle_fetch_post(req) }
      req.post(String, "retry") { |sha256| handle_newsletter_retry(req, sha256) }
      req.post(String, "rescan") { |sha256| handle_newsletter_rescan(req, sha256) }
      # A failed scan leaves one of these in the address bar.
      req.get("fetch") { req.redirect "/newsletters" }
      req.get(String, %w[retry rescan]) { req.redirect "/newsletters" }
    end

    def handle_fetch_post(req)
      @scanned_url = safe_utf8(req.params["url"]).strip
      fetch_and_ingest(req, @scanned_url, action: "fetch")
    end

    def handle_newsletter_retry(req, sha256)
      handle_newsletter_reingest(req, sha256, action: "retry")
    end

    def handle_newsletter_rescan(req, sha256)
      handle_newsletter_reingest(req, sha256, action: "rescan")
    end

    def handle_newsletter_reingest(req, sha256, action:)
      halt_unless_valid_fingerprint!(sha256, status: 404, message: "Newsletter not found")

      newsletter = deps[:repo].get_newsletter(sha256)
      req.halt 404, "Newsletter not found" unless newsletter
      if newsletter[:source_url].to_s.empty?
        return render_newsletters_error("Cannot #{action} newsletter without a source URL.")
      end

      fetch_and_ingest(req, newsletter[:source_url], force_retry: true, action: action, previous_sha256: sha256)
    end

    def fetch_and_ingest(req, url, force_retry: false, action: "fetch", previous_sha256: nil)
      deadline = ingestion_deadline
      fetched = deps[:url_fetcher].fetch_with_final_url(url, deadline: deadline)
      result = deps[:ingestion_pipeline].ingest(
        fetched[:data], source_url: url, final_url: fetched[:final_url], force_retry: force_retry,
                        deadline: deadline, previous_sha256: previous_sha256
      )
      req.redirect ingest_redirect_path(result, previous_sha256)
    rescue *INGESTION_ERRORS => e
      deps[:logger].warn(
        event: "newsletter_ingest_failed",
        action: action,
        error_class: e.class.name,
        message: e.message
      )
      render_newsletters_error(format_action_error(action, e.message))
    rescue StandardError => e
      deps[:logger].error(
        event: "newsletter_ingest_unexpected_error",
        action: action,
        error_class: e.class.name,
        message: e.message
      )
      friendly = "Something went wrong while scanning this newsletter. Please try again."
      render_newsletters_error(format_action_error(action, friendly))
    end

    # A rescan whose link now serves another issue saves that issue on its own
    # row, so show the user which one it was.
    def ingest_redirect_path(result, previous_sha256)
      saved_sha256 = result&.dig(:newsletter, :sha256)
      return "/events" if previous_sha256.nil? || saved_sha256.nil? || saved_sha256 == previous_sha256

      "/newsletters#nl-#{saved_sha256}"
    end

    def format_action_error(action, message)
      prefix = ACTION_ERROR_PREFIXES.fetch(action, DEFAULT_ACTION_ERROR_PREFIX)
      "#{prefix}: #{message}"
    end

    def render_newsletters_view
      newsletters = newsletters_by_sha_map.values
      notices = deps[:repo].list_notices
      routines = deps[:repo].list_routines
      @guide = load_guide("/newsletters", newsletters: newsletters, notices: notices, routines: routines)
      shown_notices, hidden_notices = split_by_words(notices)
      shown_routines, hidden_routines = split_by_words(routines)
      assign_newsletters_state(
        newsletters, shown_notices, shown_routines,
        default_year_groups: family_settings.default_year_groups
      )
      @newsletter_hidden = hidden_by_newsletter(hidden_notices, hidden_routines, family_settings.default_year_groups)
      view("admin/newsletters")
    end

    def render_newsletters_error(message)
      @error = message
      response.status = 422
      render_newsletters_view
    end
  end
end
