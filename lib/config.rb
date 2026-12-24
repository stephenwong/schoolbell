# frozen_string_literal: true

require "base64"
require "ipaddr"
require "uri"
require "tzinfo"
require_relative "security/host_pattern"

module SchoolBell
  class ConfigError < StandardError; end

  class Config
    EMAIL_REGEX = /\A[^@\s]+@[^@\s]+\.[^@\s]+\z/
    ALLOWED_RACK_ENVS = %w[development test production].freeze
    # The names on OpenRouter: the company, then the model.
    MODEL_REGEX = %r{\A[a-zA-Z0-9._-]+/[a-zA-Z0-9._:-]+\z}
    FIRESTORE_PREFIX_REGEX = /\A[a-zA-Z0-9_-]*\z/
    HOST_REGEX = Security::HostPattern::HOST_REGEX
    PROD_MAX_AI_CALLS = 50
    MIN_SESSION_SECRET_BYTES = 64
    AES_256_KEY_BYTES = 32

    attr_reader :rack_env, :extraction_model, :decision_model,
                :openrouter_api_key, :allowed_emails,
                :token_encryption_key, :session_secret, :google_client_id,
                :google_client_secret, :oauth_redirect_uri, :firestore_project_id,
                :firestore_prefix, :calendar_timezone, :default_calendar_id,
                :max_daily_ai_calls, :trusted_proxy_hops, :trusted_proxy_cidrs,
                :allowed_newsletter_hosts, :allowed_hosts, :scanner_ban_enabled

    def initialize(env = ENV)
      @rack_env = validate_rack_env(env.fetch("RACK_ENV", "development"))
      @extraction_model = validate_pattern(env.fetch("EXTRACTION_MODEL", "meta/muse-ember-1.1"), MODEL_REGEX,
                                           "EXTRACTION_MODEL")
      @openrouter_api_key = fetch_non_empty(env, "OPENROUTER_API_KEY")
      @allowed_emails = parse_allowed_emails(fetch_non_empty(env, "ALLOWED_EMAILS"))
      @token_encryption_key = decode_encryption_key(fetch_non_empty(env, "TOKEN_ENCRYPTION_KEY"))
      @session_secret = validate_session_secret(fetch_non_empty(env, "SESSION_SECRET"))
      @google_client_id = fetch_non_empty(env, "GOOGLE_CLIENT_ID")
      @google_client_secret = fetch_non_empty(env, "GOOGLE_CLIENT_SECRET")
      @oauth_redirect_uri, oauth_redirect_host = validate_redirect_uri(fetch_non_empty(env, "OAUTH_REDIRECT_URI"))
      @firestore_project_id = fetch_non_empty(env, "FIRESTORE_PROJECT_ID")
      @firestore_prefix = validate_pattern(env.fetch("FIRESTORE_PREFIX", ""), FIRESTORE_PREFIX_REGEX,
                                           "FIRESTORE_PREFIX")
      @calendar_timezone = validate_timezone!(env.fetch("CALENDAR_TIMEZONE", "Australia/Sydney"))
      @default_calendar_id = fetch_non_empty(env, "DEFAULT_CALENDAR_ID")
      @max_daily_ai_calls = validate_max_daily_calls(fetch_non_empty(env, "MAX_DAILY_AI_CALLS"))
      init_security_settings(env, oauth_redirect_host)
      @decision_model = validate_decision_model(env)
    end

    def production?
      rack_env == "production"
    end

    private

    def validate_rack_env(raw)
      unless ALLOWED_RACK_ENVS.include?(raw)
        raise ConfigError, "RACK_ENV must be one of #{ALLOWED_RACK_ENVS.join(", ")}"
      end

      raw
    end

    def validate_pattern(raw, regex, name)
      raise ConfigError, "#{name} contains invalid characters" unless regex.match?(raw)

      raw
    end

    def validate_decision_model(env)
      validate_pattern(env.fetch("DECISION_MODEL", "google/gemini-decision-2"),
                       MODEL_REGEX, "DECISION_MODEL")
    end

    def fetch_non_empty(env, key)
      val = env[key]
      raise ConfigError, "Missing or empty #{key}" if val.nil? || val.strip.empty?

      val.strip
    end

    def parse_csv_list(raw)
      raw.to_s.split(",").map { |item| item.strip.downcase }.reject(&:empty?).uniq
    end

    def parse_unsigned_int(raw, error_message)
      raise ConfigError, error_message unless /\A\d+\z/.match?(raw)

      Integer(raw, 10)
    end

    def parse_allowlist(raw, pattern:, invalid_message:, empty_message: nil, strip_trailing_dot: false)
      items = parse_csv_list(raw)
      items = items.map { |item| Security::HostPattern.strip_trailing_dot(item) } if strip_trailing_dot
      raise ConfigError, empty_message if empty_message && items.empty?

      invalid = items.grep_v(pattern)
      raise ConfigError, invalid_message unless invalid.empty?

      items.freeze
    end

    def parse_allowed_emails(raw)
      parse_allowlist(
        raw, pattern: EMAIL_REGEX,
             invalid_message: "ALLOWED_EMAILS contains invalid email format",
             empty_message: "ALLOWED_EMAILS must contain at least one email"
      )
    end

    def decode_encryption_key(raw)
      decoded = Base64.strict_decode64(raw)
      raise ConfigError, "TOKEN_ENCRYPTION_KEY must decode to 32 bytes" unless decoded.bytesize == AES_256_KEY_BYTES

      decoded
    rescue ArgumentError
      raise ConfigError, "TOKEN_ENCRYPTION_KEY must be valid strict base64"
    end

    def validate_session_secret(raw)
      raise ConfigError, "SESSION_SECRET must be at least 64 bytes" if raw.bytesize < MIN_SESSION_SECRET_BYTES

      raw
    end

    def validate_redirect_uri(raw)
      uri = URI.parse(raw)
      unless %w[http https].include?(uri.scheme) && uri.host && !uri.host.empty?
        raise ConfigError, "OAUTH_REDIRECT_URI must be a valid HTTP(S) URL"
      end
      raise ConfigError, "OAUTH_REDIRECT_URI must use https:// in production" if production? && uri.scheme != "https"

      host = Security::HostPattern.strip_trailing_dot(uri.host.downcase)
      raise ConfigError, "OAUTH_REDIRECT_URI contains invalid host" unless HOST_REGEX.match?(host)

      [raw, host]
    rescue URI::InvalidURIError
      raise ConfigError, "OAUTH_REDIRECT_URI is malformed"
    end

    def validate_max_daily_calls(raw)
      val = parse_unsigned_int(raw, "MAX_DAILY_AI_CALLS must be a positive integer")
      raise ConfigError, "MAX_DAILY_AI_CALLS must be > 0" if val <= 0
      if production? && val > PROD_MAX_AI_CALLS
        raise ConfigError, "MAX_DAILY_AI_CALLS cannot exceed #{PROD_MAX_AI_CALLS} in production"
      end

      val
    end

    def validate_trusted_proxy_hops(raw)
      message = "TRUSTED_PROXY_HOPS must be an integer between 1 and 5"
      val = parse_unsigned_int(raw, message)
      raise ConfigError, message unless (1..5).cover?(val)

      val
    end

    def parse_trusted_proxy_cidrs(raw)
      cidrs = parse_csv_list(raw)
      cidrs.each do |cidr|
        IPAddr.new(cidr)
      rescue ArgumentError
        raise ConfigError, "TRUSTED_PROXY_CIDRS contains invalid CIDR: #{cidr}"
      end
      cidrs.freeze
    end

    def validate_timezone!(zone)
      TZInfo::Timezone.get(zone)
      zone
    rescue TZInfo::InvalidTimezoneIdentifier
      raise ConfigError, "CALENDAR_TIMEZONE is not a valid timezone: #{zone}"
    end

    def init_security_settings(env, oauth_redirect_host)
      @trusted_proxy_hops = validate_trusted_proxy_hops(env.fetch("TRUSTED_PROXY_HOPS", "1"))
      @trusted_proxy_cidrs = parse_trusted_proxy_cidrs(env["TRUSTED_PROXY_CIDRS"])
      if production? && @trusted_proxy_cidrs.empty?
        raise ConfigError, "TRUSTED_PROXY_CIDRS must be configured in production"
      end

      @allowed_newsletter_hosts = parse_allowed_newsletter_hosts(env["ALLOWED_NEWSLETTER_HOSTS"])
      @allowed_hosts = parse_allowed_hosts(env["ALLOWED_HOSTS"], oauth_redirect_host)
      @scanner_ban_enabled = bool_default_true?(env["SCANNER_BAN_ENABLED"])
    end

    def parse_allowed_newsletter_hosts(raw)
      empty_message = "ALLOWED_NEWSLETTER_HOSTS must contain at least one host in production" if production?
      parse_allowlist(
        raw, pattern: HOST_REGEX,
             invalid_message: "ALLOWED_NEWSLETTER_HOSTS contains invalid host format",
             empty_message: empty_message, strip_trailing_dot: true
      )
    end

    def parse_allowed_hosts(raw, oauth_redirect_host)
      hosts = parse_allowlist(raw, pattern: HOST_REGEX,
                                   invalid_message: "ALLOWED_HOSTS contains invalid host format",
                                   strip_trailing_dot: true)
      return hosts unless hosts.empty?
      return [oauth_redirect_host].freeze if production?

      [].freeze
    end

    def bool_default_true?(raw)
      return true if raw.nil?

      case raw.strip.downcase
      when "true", "1" then true
      when "false", "0" then false
      else raise ConfigError, "SCANNER_BAN_ENABLED must be true or false"
      end
    end
  end
end
