# frozen_string_literal: true

module SchoolBell
  module AdminNewslettersHandlers
    INGESTION_ERRORS = [
      Ingestion::UrlFetchError, Ingestion::HtmlExtractionError, Ingestion::QuotaError,
      Extraction::ExtractionError, Extraction::SanitizationError
    ].freeze

    private

    def handle_admin_sources(req)
      req.is { req.get { render_sources_view } }
      req.post("fetch") { handle_fetch_post(req) }
      req.post(String, "retry") { |sha256| handle_newsletter_retry(req, sha256) }
      req.post(String, "rescan") { |sha256| handle_newsletter_rescan(req, sha256) }
    end

    def handle_fetch_post(req)
      fetch_and_ingest(req, req.params["url"].to_s.strip)
    end

    def handle_newsletter_retry(req, sha256)
      handle_newsletter_reingest(req, sha256, action: "retry")
    end

    def handle_newsletter_rescan(req, sha256)
      handle_newsletter_reingest(req, sha256, action: "rescan")
    end

    def handle_newsletter_reingest(req, sha256, action:)
      req.halt 404, "Newsletter not found" unless /\A[a-f0-9]{64}\z/.match?(sha256)

      newsletter = deps[:repo].get_newsletter(sha256)
      req.halt 404, "Newsletter not found" unless newsletter
      if newsletter[:source_url].to_s.empty?
        return render_sources_error("Cannot #{action} newsletter without a source URL.")
      end

      fetch_and_ingest(req, newsletter[:source_url], force_retry: true)
    end

    def fetch_and_ingest(req, url, force_retry: false)
      html_bytes = deps[:url_fetcher].fetch(url)
      deps[:ingestion_pipeline].ingest(html_bytes, source_url: url, force_retry: force_retry)
      req.redirect "/events"
    rescue *INGESTION_ERRORS => e
      render_sources_error(e.message)
    end

    def render_sources_view
      @newsletters = deps[:repo].list_newsletters
      view("admin/sources")
    end

    def render_sources_error(message)
      @error = message
      response.status = 422
      render_sources_view
    end
  end
end
