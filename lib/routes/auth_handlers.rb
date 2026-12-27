# frozen_string_literal: true

require_relative "../auth/errors"
require_relative "../session_keys"
require_relative "request_records"
require_relative "route_params"

module SchoolBell
  module AuthHandlers
    include RequestRecords
    include RouteParams

    OAUTH_CALLBACK_MAX_AGE_SECONDS = 300
    OAUTH_SESSION_KEYS = SessionKeys::OAUTH
    SIGNED_OUT_MESSAGE = "Your sign-in has expired, so nothing was changed."

    private

    def handle_auth_routes(req)
      req.get("login") { start_oauth_login(req) }
      req.get("callback") { handle_oauth_callback(req) }
      req.post("logout") { handle_logout(req) }
      req.post("disconnect") { handle_disconnect(req) }
    end

    def handle_logout(req)
      require_authenticated_mutation!(req, "Unauthenticated or revoked logout rejected")
      deps[:repo].revoke_sessions!(current_sub)
      deps[:logger].info(event: "auth_logout", message: "User logged out", user_sub: current_sub)
      clear_session
      req.redirect "/demo"
    end

    def handle_disconnect(req)
      require_authenticated_mutation!(req, "Unauthenticated or revoked disconnect rejected")
      begin
        disconnect_user(current_sub)
      ensure
        revoke_sessions_safely
        clear_session
      end
      req.redirect "/demo"
    end

    # Disconnect-only: logout keeps its bare revoke above, whose failures
    # propagate (500, session retained) instead of being swallowed here.
    def revoke_sessions_safely
      deps[:repo].revoke_sessions!(current_sub)
    rescue StandardError => e
      deps[:logger].warn(event: "auth_disconnect_revoke_failed",
                         message: "Session revocation failed during disconnect",
                         user_sub: current_sub, error_class: e.class.name)
    end

    def require_authenticated_mutation!(req, message)
      check_csrf!
      return if authenticated_session?(fresh: true)

      clear_session
      deps[:logger].warn(event: "session_revoked_rejected", message: message)
      halt_signed_out(req)
    end

    # For a button pressed on a page that was open when the sign-in expired. The
    # page's script adds the link when only part of the page is being replaced.
    def halt_signed_out(req)
      req.halt 401, htmx_request? ? SIGNED_OUT_MESSAGE : view("signed_out", locals: { message: SIGNED_OUT_MESSAGE })
    end

    # Single-flow semantics (accepted): the cookie session holds only one
    # in-flight OAuth flow (state/nonce/verifier/started_at), so starting a
    # second login in another tab overwrites the first flow and both
    # callbacks fail closed with 403. Retry the login from a single tab.
    def start_oauth_login(req)
      auth = deps[:oauth].authorization_url(reconsent: req.params["reconsent"] == "1")
      session[SessionKeys::OAUTH_STATE] = auth[:state]
      session[SessionKeys::OAUTH_NONCE] = auth[:nonce]
      session[SessionKeys::OAUTH_CODE_VERIFIER] = auth[:code_verifier]
      session[SessionKeys::OAUTH_STARTED_AT] = Time.now.to_i
      req.redirect auth[:url]
    end

    def handle_oauth_callback(req)
      started_at = session.delete(SessionKeys::OAUTH_STARTED_AT)
      if invalid_oauth_callback?(req, started_at)
        reject_auth(req, "auth_failed", "Invalid or expired OAuth callback", "Authentication failed")
      end

      result = exchange_oauth_code(req)
      deps[:logger].info(event: "auth_login", message: "Authorized login", user_sub: result[:sub], authorized: true)
      reconsent_needed = !result[:refresh_token_present] &&
                         !deps[:oauth].refresh_token_present?(sub: result[:sub])
      return redirect_to_reconsent(req) if reconsent_needed

      establish_session(result)
      req.redirect first_page
    rescue Auth::UnauthorizedEmailError
      reject_auth(req, "auth_rejected", "Allowlist rejected login", "Forbidden: account is not allowlisted")
    rescue Auth::InsufficientScopeError
      redirect_to_reconsent(req)
    rescue Auth::OAuthError => e
      reject_auth(req, "auth_failed", e.message, "Authentication failed")
    end

    def invalid_oauth_callback?(req, started_at)
      req.params["error"] || oauth_code(req).empty? ||
        started_at.nil? || (Time.now.to_i - started_at.to_i) > OAUTH_CALLBACK_MAX_AGE_SECONDS
    end

    def oauth_code(req)
      safe_utf8(req.params["code"]).strip
    end

    def establish_session(result)
      # Fetch the revocation version before mutating the session so a failed
      # read cannot commit a half-established {sub, email} session.
      version = deps[:repo].session_min_version(result[:sub], fresh: true)
      clear_session
      session[SessionKeys::SUB] = result[:sub]
      session[SessionKeys::EMAIL] = result[:email]
      session[SessionKeys::VERSION] = version
    end

    # Where a signed-in person starts: This week once they have finished Getting
    # started (BL-036). Events doubles as the fallback, so sign-in still works.
    def first_page
      family_settings.guide_finished?(current_sub) ? "/week" : "/events"
    rescue StandardError => e
      deps[:logger].warn(event: "first_page_failed", message: e.message, error_class: e.class.name)
      "/events"
    end

    def redirect_to_reconsent(req)
      clear_oauth_flow
      req.redirect "/auth/login?reconsent=1"
    end

    def exchange_oauth_code(req)
      deps[:oauth].exchange_code(
        code: oauth_code(req),
        state: req.params["state"],
        expected_state: session.delete(SessionKeys::OAUTH_STATE),
        expected_nonce: session.delete(SessionKeys::OAUTH_NONCE),
        code_verifier: session.delete(SessionKeys::OAUTH_CODE_VERIFIER)
      )
    end

    def reject_auth(req, event, log_msg, body)
      deps[:logger].warn(event: event, message: log_msg, authorized: false)
      clear_oauth_flow
      req.halt 403, body
    end

    def clear_oauth_flow
      OAUTH_SESSION_KEYS.each { |key| session.delete(key) }
    end

    def disconnect_user(sub)
      token = deps[:oauth].decrypt_refresh_token_if_present(sub: sub)
      if token && !deps[:oauth].revoke(token)
        deps[:logger].warn(event: "auth_revoke_failed", message: "OAuth token revocation failed", user_sub: sub)
      end
      deps[:repo].delete_oauth_token(sub)
      deps[:logger].info(event: "auth_disconnect", message: "User disconnected OAuth", user_sub: sub)
    rescue Auth::DecryptionError => e
      deps[:logger].warn(event: "auth_disconnect_decrypt_failed",
                         message: "Stored OAuth token could not be decrypted during disconnect",
                         user_sub: sub, error_class: e.class.name)
      deps[:repo].delete_oauth_token(sub)
    end
  end
end
