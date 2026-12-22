# frozen_string_literal: true

module SchoolBell
  module Auth
    class OAuthError < StandardError; end
    class StateMismatchError < OAuthError; end
    class InvalidIdTokenError < OAuthError; end
    class InsufficientScopeError < OAuthError; end
    class InvalidGrantError < OAuthError; end
    class UnauthorizedEmailError < StandardError; end
    class DecryptionError < StandardError; end
  end
end
