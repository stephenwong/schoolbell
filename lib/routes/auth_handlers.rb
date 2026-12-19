# frozen_string_literal: true

module SchoolBell
  module AuthHandlers
    private

    def handle_auth_routes(req)
      req.get("login") { start_oauth_login(req) }
      req.get("callback") { handle_oauth_callback(req) }
      req.post "logout" do
        check_csrf!
        deps[:repo].revoke_sessions!(current_sub) if current_sub
        deps[:logger].info(event: "auth_logout", message: "User logged out", user_sub: current_sub)
        clear_session
        req.redirect "/demo"
      end
      req.post "disconnect" do
        check_csrf!
        if current_sub
          disconnect_user(current_sub)
          deps[:repo].revoke_sessions!(current_sub)
        end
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
      return redirect_to_reconsent(req) if !result[:refresh_token_present] && stored&.dig(:encrypted_refresh_token).nil?

      establish_session(result)
      req.redirect "/events"
    rescue Auth::UnauthorizedEmailError
      reject_auth(req, "auth_rejected", "Allowlist rejected login", "Forbidden: account is not allowlisted")
    rescue Auth::InsufficientScopeError
      redirect_to_reconsent(req)
    rescue Auth::OAuthError => e
      reject_auth(req, "auth_failed", e.message, "Authentication failed")
    end

    def establish_session(result)
      clear_session
      session["sub"] = result[:sub]
      session["email"] = result[:email]
      session["sv"] = deps[:repo].session_min_version(result[:sub])
    end

    def redirect_to_reconsent(req)
      clear_session
      req.redirect "/auth/login?reconsent=1"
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
        unless deps[:oauth].revoke(token)
          deps[:logger].warn(event: "auth_revoke_failed", message: "OAuth token revocation failed", user_sub: sub)
        end
      end
      deps[:repo].delete_oauth_token(sub)
      deps[:logger].info(event: "auth_disconnect", message: "User disconnected OAuth", user_sub: sub)
    rescue Auth::DecryptionError
      deps[:repo].delete_oauth_token(sub)
    end
  end
end
