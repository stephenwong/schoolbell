# frozen_string_literal: true

module SchoolBell
  module SessionKeys
    SUB = "sub"
    EMAIL = "email"
    VERSION = "sv"
    AUTHENTICATED = [SUB, EMAIL, VERSION].freeze
    OAUTH_STATE = "oauth_state"
    OAUTH_NONCE = "oauth_nonce"
    OAUTH_CODE_VERIFIER = "oauth_code_verifier"
    OAUTH_STARTED_AT = "oauth_started_at"
    OAUTH = [OAUTH_STATE, OAUTH_NONCE, OAUTH_CODE_VERIFIER, OAUTH_STARTED_AT].freeze
  end
end
