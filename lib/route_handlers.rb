# frozen_string_literal: true

module SchoolBell
  module DemoHandlers
    private

    def handle_demo_routes(req)
      @demo_mode = true
      req.is { req.get { @notices = load_demo_events and view("demo") } }

      req.on "notices", String do |id|
        check_csrf!
        notice = load_demo_events.find { |ev| ev[:id] == id }
        req.halt 404, "Demo notice not found" unless notice
        handle_demo_notice_post(req, notice)
      end
    end

    def handle_demo_notice_post(req, notice)
      req.post "approve" do
        render("_notice_card", locals: { notice: notice.merge(status: "approved", sync_status: "demo_synced"),
                                         demo_mode: true })
      end
      req.post "skip" do
        render("_notice_card", locals: { notice: notice.merge(status: "skipped"), demo_mode: true })
      end
      req.post "edit" do
        updated = notice.merge(sanitize_notice_params(req.params).transform_keys(&:to_sym))
        updated[:needs_review] = updated[:confidence].to_f < 0.7
        render("_notice_card", locals: { notice: updated, demo_mode: true })
      end
    end
  end

  module AuthHandlers
    private

    def handle_auth_routes(req)
      req.get("login") { start_oauth_login(req) }
      req.get("callback") { handle_oauth_callback(req) }
      req.post "logout" do
        check_csrf!
        deps[:logger].info(event: "auth_logout", message: "User logged out", user_sub: current_sub)
        clear_session
        req.redirect "/demo"
      end
      req.post "disconnect" do
        check_csrf!
        disconnect_user(current_sub) if current_sub
        clear_session
        req.redirect "/demo"
      end
    end

    def start_oauth_login(req)
      auth = deps[:oauth].authorization_url(reconsent: req.params["reconsent"] == "1")
      session["oauth_state"] = auth[:state]
      session["oauth_nonce"] = auth[:nonce]
      session["oauth_code_verifier"] = auth[:code_verifier]
      req.redirect auth[:url]
    end

    def handle_oauth_callback(req)
      result = exchange_oauth_code(req)
      deps[:logger].info(event: "auth_login", message: "Authorized login", user_sub: result[:sub], authorized: true)
      stored = deps[:repo].get_oauth_token(result[:sub])
      if !result[:refresh_token_present] && stored&.dig(:encrypted_refresh_token).nil?
        clear_session
        req.redirect "/auth/login?reconsent=1"
      end
      clear_session
      session["sub"] = result[:sub]
      req.redirect "/admin/queue"
    rescue Auth::UnauthorizedEmailError
      reject_auth(req, "auth_rejected", "Allowlist rejected login", "Forbidden: account is not allowlisted")
    rescue Auth::InsufficientScopeError
      clear_session
      req.redirect "/auth/login?reconsent=1"
    rescue Auth::OAuthError => e
      reject_auth(req, "auth_failed", e.message, "Authentication failed")
    end

    def exchange_oauth_code(req)
      deps[:oauth].exchange_code(
        code: req.params["code"],
        state: req.params["state"],
        expected_state: session.delete("oauth_state"),
        expected_nonce: session.delete("oauth_nonce"),
        code_verifier: session.delete("oauth_code_verifier")
      )
    end

    def reject_auth(req, event, log_msg, body)
      deps[:logger].warn(event: event, message: log_msg, authorized: false)
      clear_session
      req.halt 403, body
    end

    def disconnect_user(sub)
      record = deps[:repo].get_oauth_token(sub)
      if record&.dig(:encrypted_refresh_token)
        token = deps[:token_cipher].decrypt(record[:encrypted_refresh_token], sub: sub)
        deps[:oauth].revoke(token)
      end
      deps[:repo].delete_oauth_token(sub)
      deps[:logger].info(event: "auth_disconnect", message: "User disconnected OAuth", user_sub: sub)
    rescue Auth::DecryptionError
      deps[:repo].delete_oauth_token(sub)
    end
  end

  module AdminHandlers
    private

    def handle_admin_routes(req)
      @demo_mode = false
      req.get("queue") { @notices = deps[:repo].list_notices and view("admin/queue") }
      req.on("notices", String) { |fingerprint| handle_admin_notice_action(req, fingerprint) }
      req.on("sources") { handle_admin_sources(req) }
      req.post("newsletters", String, "retry") { |sha256| handle_newsletter_retry(req, sha256) }
      req.get "settings" do
        @token_record = deps[:repo].get_oauth_token(current_sub)
        @calendar_id = deps[:config].default_calendar_id
        @timezone = deps[:config].calendar_timezone
        view("admin/settings")
      end
    end

    def handle_admin_notice_action(req, fingerprint)
      notice = deps[:repo].get_notice(fingerprint)
      req.halt 404, "Notice not found" unless notice

      req.post("edit") do
        respond_notice(req, deps[:repo].update_notice_fields(fingerprint, sanitize_notice_params(req.params)))
      end
      req.post("approve") { respond_notice(req, sync_notice_to_calendar(notice, recreate: false)) }
      req.post("recreate") { respond_notice(req, sync_notice_to_calendar(notice, recreate: true)) }
      req.post("skip") { respond_notice(req, deps[:repo].update_notice_sync(fingerprint, status: "skipped")) }
    end

    def sync_notice_to_calendar(notice, recreate: false)
      sync_service = build_sync_service_for(current_sub)
      result = sync_service.sync_event(recreate ? notice.merge(cal_event_id: nil) : notice)

      if result[:sync_status] == "detached"
        deps[:repo].update_notice_sync(notice[:fingerprint], sync_status: "detached")
      else
        deps[:repo].update_notice_sync(
          notice[:fingerprint], status: "approved",
                                cal_event_id: result[:cal_event_id], sync_status: result[:sync_status]
        )
      end
    rescue Auth::InvalidGrantError, Auth::InsufficientScopeError
      response.status = 401
      notice.merge(sync_error: "Google Calendar authorization expired. Please reconnect.")
    end

    def respond_notice(req, notice)
      return render("_notice_card", locals: { notice: notice, demo_mode: false }) if htmx_request?

      req.redirect "/admin/queue"
    end

    def handle_admin_sources(req)
      req.get { render_sources_view }
      req.post("upload") { handle_upload_post(req) }
      req.post("fetch") { handle_fetch_post(req) }
    end

    def handle_upload_post(req)
      file_param = req.params["pdf"]
      pdf_bytes = read_bounded_upload(file_param.is_a?(Hash) ? file_param[:tempfile] : nil)
      req.halt 400, "No PDF uploaded" unless pdf_bytes
      ingest_pdf_bytes(pdf_bytes)
      req.redirect "/admin/queue"
    rescue Ingestion::PdfValidationError, Ingestion::QuotaError,
           Extraction::ExtractionError, Extraction::SanitizationError => e
      render_sources_error(e.message)
    end

    def handle_fetch_post(req)
      url = req.params["url"].to_s.strip
      ingest_pdf_bytes(deps[:url_fetcher].fetch(url), source_url: url)
      req.redirect "/admin/queue"
    rescue Ingestion::UrlFetchError, Ingestion::PdfValidationError, Ingestion::QuotaError,
           Extraction::ExtractionError, Extraction::SanitizationError => e
      render_sources_error(e.message)
    end

    def handle_newsletter_retry(req, sha256)
      newsletter = deps[:repo].get_newsletter(sha256)
      req.halt 404, "Newsletter not found" unless newsletter
      if newsletter[:source_url].to_s.empty?
        return render_sources_error("Cannot retry upload without source URL; please re-upload the PDF.")
      end

      pdf_bytes = deps[:url_fetcher].fetch(newsletter[:source_url])
      ingest_pdf_bytes(pdf_bytes, source_url: newsletter[:source_url], force_retry: true)
      req.redirect "/admin/queue"
    rescue Ingestion::UrlFetchError, Ingestion::PdfValidationError, Ingestion::QuotaError,
           Extraction::ExtractionError, Extraction::SanitizationError => e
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
