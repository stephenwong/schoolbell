# frozen_string_literal: true

module SchoolBell
  module Auth
    class OAuthError < StandardError; end
    class StateMismatchError < OAuthError; end
    class InvalidIdTokenError < OAuthError; end
    # Google's signing keys couldn't be read, so the token was never checked.
    class JwksUnavailableError < InvalidIdTokenError; end
    class InsufficientScopeError < OAuthError; end
    class InvalidGrantError < OAuthError; end
    class UnauthorizedEmailError < StandardError; end
    class DecryptionError < StandardError; end
  end
end
