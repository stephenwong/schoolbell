# frozen_string_literal: true

module SchoolBell
  module DemoHandlers
    private

    def handle_demo_routes(req)
      @demo_mode = true
      req.is { req.get { @notices = sort_notices_by_date(load_demo_events) and view("demo") } }

      req.on "notices" do
        check_csrf!
        req.post "skip_remaining" do
          skipped = sort_notices_by_date(load_demo_events).map { |ev| ev.merge(status: "skipped") }
          render("_notice_list", locals: { notices: skipped, demo_mode: true })
        end
        req.on String do |id|
          notice = load_demo_events.find { |ev| ev[:id] == id }
          req.halt 404, "Demo notice not found" unless notice
          handle_demo_notice_post(req, notice)
        end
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
      req.post "restore" do
        render("_notice_card", locals: { notice: notice.merge(status: "pending"), demo_mode: true })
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
      req.redirect "/events"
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
      req.get("events") { @notices = sort_notices_by_date(deps[:repo].list_notices) and view("admin/queue") }
      req.on "notices" do
        req.post("skip_remaining") { handle_skip_remaining(req) }
        req.on(String) { |fingerprint| handle_admin_notice_action(req, fingerprint) }
      end
      req.on("newsletters") { handle_admin_sources(req) }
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
      req.post("restore") { respond_notice(req, deps[:repo].update_notice_sync(fingerprint, status: "pending")) }
    end

    def handle_skip_remaining(req)
      notices = sort_notices_by_date(deps[:repo].list_notices).map do |notice|
        if notice[:status] == "pending"
          deps[:repo].update_notice_sync(notice[:fingerprint], status: "skipped")
        else
          notice
        end
      end
      return render("_notice_list", locals: { notices: notices, demo_mode: false }) if htmx_request?

      req.redirect "/events"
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
      return req.redirect "/auth/login?reconsent=1" if notice[:sync_error]

      req.redirect "/events"
    end

    def handle_admin_sources(req)
      req.is { req.get { render_sources_view } }
      req.post("fetch") { handle_fetch_post(req) }
      req.post(String, "retry") { |sha256| handle_newsletter_retry(req, sha256) }
    end

    def handle_fetch_post(req)
      url = req.params["url"].to_s.strip
      ingest_newsletter_html(deps[:url_fetcher].fetch(url), source_url: url)
      req.redirect "/events"
    rescue Ingestion::UrlFetchError, Ingestion::HtmlExtractionError, Ingestion::QuotaError,
           Extraction::ExtractionError, Extraction::SanitizationError => e
      render_sources_error(e.message)
    end

    def handle_newsletter_retry(req, sha256)
      newsletter = deps[:repo].get_newsletter(sha256)
      req.halt 404, "Newsletter not found" unless newsletter
      if newsletter[:source_url].to_s.empty?
        return render_sources_error("Cannot retry newsletter without a source URL.")
      end

      html_bytes = deps[:url_fetcher].fetch(newsletter[:source_url])
      ingest_newsletter_html(html_bytes, source_url: newsletter[:source_url], force_retry: true)
      req.redirect "/events"
    rescue Ingestion::UrlFetchError, Ingestion::HtmlExtractionError, Ingestion::QuotaError,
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
