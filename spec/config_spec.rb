# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/config"
require_relative "support/test_env"
require_relative "../lib/security/request_guard"

RSpec.describe SchoolBell::Config do
  let(:valid_env) do
    TEST_ENV.merge(
      "RACK_ENV" => "development",
      "OPENROUTER_API_KEY" => "key-123",
      "ALLOWED_EMAILS" => " Parent1@Household.Test , parent2@household.test ",
      "TOKEN_ENCRYPTION_KEY" => Base64.strict_encode64("a" * 32),
      "SESSION_SECRET" => "s" * 64,
      "GOOGLE_CLIENT_ID" => "client-id",
      "GOOGLE_CLIENT_SECRET" => "client-secret",
      "FIRESTORE_PROJECT_ID" => "schoolbell-dev",
      "FIRESTORE_PREFIX" => "custom_"
    )
  end

  def prod_env(overrides = {})
    valid_env.merge(
      "RACK_ENV" => "production",
      "OAUTH_REDIRECT_URI" => "https://schoolbell.example.com/auth/callback",
      "ALLOWED_NEWSLETTER_HOSTS" => "school.example.edu.au",
      "TRUSTED_PROXY_CIDRS" => "203.0.113.0/24"
    ).merge(overrides)
  end

  def build_config(env = valid_env)
    described_class.new(env)
  end

  def expect_config_error(env, matcher)
    expect { build_config(env) }.to raise_error(SchoolBell::ConfigError, matcher)
  end

  it "loads valid configuration and normalizes allowed_emails" do
    config = build_config

    expect(config.allowed_emails).to eq(["parent1@household.test", "parent2@household.test"])
    expect(config.token_encryption_key.bytesize).to eq(32)
    expect(config.max_daily_ai_calls).to eq(20)
    expect(config.firestore_prefix).to eq("custom_")
    expect(config.trusted_proxy_hops).to eq(1)
    expect(config.allowed_newsletter_hosts).to eq([])
    expect(config.allowed_hosts).to eq([])
    expect(config.scanner_ban_enabled).to be(true)
    expect(config.decision_model).to eq("google/gemini-decision-2")
    expect(config.production?).to be(false)
  end

  it "reuses the shared host pattern for config and request guard" do
    expect(described_class::HOST_REGEX).to eq(SchoolBell::Security::RequestGuard::HOST_PATTERN)
  end

  it "preserves validation order so earlier env errors raise before invalid decision model" do
    env = valid_env.merge("OPENROUTER_API_KEY" => "  ", "DECISION_MODEL" => "bad/../model")

    expect_config_error(env, /OPENROUTER_API_KEY/)
  end

  it "parses and validates DECISION_MODEL" do
    cfg = build_config(valid_env.merge("DECISION_MODEL" => "google/gemini-decision-1"))
    expect(cfg.decision_model).to eq("google/gemini-decision-1")

    expect_config_error(valid_env.merge("DECISION_MODEL" => "bad/../model"), /DECISION_MODEL/)
  end

  it "parses ALLOWED_NEWSLETTER_HOSTS and requires it in production" do
    env = valid_env.merge("ALLOWED_NEWSLETTER_HOSTS" => " School.Example.EDU.AU , news.example.org ")
    cfg = build_config(env)
    expect(cfg.allowed_newsletter_hosts).to eq(["school.example.edu.au", "news.example.org"])

    expect_config_error(valid_env.merge("ALLOWED_NEWSLETTER_HOSTS" => "https://bad.example.com"),
                        /ALLOWED_NEWSLETTER_HOSTS/)

    expect_config_error(prod_env.except("ALLOWED_NEWSLETTER_HOSTS"), /ALLOWED_NEWSLETTER_HOSTS/)
  end

  it "parses ALLOWED_HOSTS and defaults to oauth_redirect_uri host in production" do
    cfg = build_config(valid_env.merge("ALLOWED_HOSTS" => " App.Example.COM , alt.example.com "))
    expect(cfg.allowed_hosts).to eq(["app.example.com", "alt.example.com"])

    prod = prod_env("OAUTH_REDIRECT_URI" => "https://SchoolBell.Example.COM/auth/callback")
    expect(build_config(prod).allowed_hosts).to eq(["schoolbell.example.com"])
  end

  it "canonicalizes a single trailing dot in ALLOWED_HOSTS and newsletter hosts" do
    cfg = build_config(valid_env.merge("ALLOWED_HOSTS" => "App.Example.COM."))
    expect(cfg.allowed_hosts).to eq(["app.example.com"])

    cfg = build_config(valid_env.merge("ALLOWED_NEWSLETTER_HOSTS" => "News.Example.ORG."))
    expect(cfg.allowed_newsletter_hosts).to eq(["news.example.org"])

    expect_config_error(valid_env.merge("ALLOWED_HOSTS" => "app.example.com.."), /ALLOWED_HOSTS/)
  end

  it "canonicalizes a trailing-dot OAuth redirect host instead of silently disabling host checks" do
    prod = prod_env("OAUTH_REDIRECT_URI" => "https://schoolbell.example.com./auth/callback")
    expect(build_config(prod).allowed_hosts).to eq(["schoolbell.example.com"])
  end

  it "rejects an OAuth redirect URI whose host fails the shared host pattern" do
    expect_config_error(valid_env.merge("OAUTH_REDIRECT_URI" => "https://bad_host.example.com/cb"),
                        /OAUTH_REDIRECT_URI/)
  end

  it "parses SCANNER_BAN_ENABLED with default true" do
    expect(build_config(valid_env.merge("SCANNER_BAN_ENABLED" => "false")).scanner_ban_enabled).to be(false)
    expect(build_config(valid_env.merge("SCANNER_BAN_ENABLED" => "0")).scanner_ban_enabled).to be(false)
    expect(build_config(valid_env.merge("SCANNER_BAN_ENABLED" => "true")).scanner_ban_enabled).to be(true)
    expect(build_config(valid_env.merge("SCANNER_BAN_ENABLED" => "1")).scanner_ban_enabled).to be(true)
  end

  it "rejects invalid SCANNER_BAN_ENABLED values" do
    %w[flase yes].each do |bad|
      expect_config_error(valid_env.merge("SCANNER_BAN_ENABLED" => bad), /SCANNER_BAN_ENABLED/)
    end
    expect_config_error(valid_env.merge("SCANNER_BAN_ENABLED" => ""), /SCANNER_BAN_ENABLED/)
  end

  it "parses optional TRUSTED_PROXY_CIDRS and rejects invalid CIDRs" do
    cfg = build_config(valid_env.merge("TRUSTED_PROXY_CIDRS" => "10.0.0.0/8, 203.0.113.0/24"))
    expect(cfg.trusted_proxy_cidrs).to eq(["10.0.0.0/8", "203.0.113.0/24"])
    expect(build_config.trusted_proxy_cidrs).to eq([])
    expect_config_error(valid_env.merge("TRUSTED_PROXY_CIDRS" => "not-a-cidr"), /TRUSTED_PROXY_CIDRS/)
    expect_config_error(valid_env.merge("TRUSTED_PROXY_CIDRS" => "10.0.0.0/33"), /TRUSTED_PROXY_CIDRS/)
  end

  it "requires TRUSTED_PROXY_CIDRS in production" do
    prod = prod_env
    expect_config_error(prod.except("TRUSTED_PROXY_CIDRS"), /TRUSTED_PROXY_CIDRS/)
    expect_config_error(prod.except("TRUSTED_PROXY_CIDRS").merge("TRUSTED_PROXY_HOPS" => "2"), /TRUSTED_PROXY_CIDRS/)
    cfg = build_config(prod.merge("TRUSTED_PROXY_HOPS" => "2"))
    expect(cfg.trusted_proxy_cidrs).to eq(["203.0.113.0/24"])
  end

  it "validates CALENDAR_TIMEZONE" do
    expect_config_error(valid_env.merge("CALENDAR_TIMEZONE" => "Not/AZone"), /CALENDAR_TIMEZONE/)
  end

  it "rejects malformed ALLOWED_HOSTS entries" do
    ["https://foo", "bad host", "*.example.com"].each do |bad|
      expect_config_error(valid_env.merge("ALLOWED_HOSTS" => bad), /ALLOWED_HOSTS/)
    end
  end

  it "parses TRUSTED_PROXY_HOPS and validates range 1..5" do
    expect(build_config(valid_env.merge("TRUSTED_PROXY_HOPS" => "2")).trusted_proxy_hops).to eq(2)
    expect(build_config(valid_env.merge("TRUSTED_PROXY_HOPS" => "5")).trusted_proxy_hops).to eq(5)

    %w[0 6 -1 abc].each do |bad|
      expect_config_error(valid_env.merge("TRUSTED_PROXY_HOPS" => bad), /TRUSTED_PROXY_HOPS/)
    end
  end

  it "fails boot when required env vars are missing or empty" do
    %w[OPENROUTER_API_KEY ALLOWED_EMAILS TOKEN_ENCRYPTION_KEY SESSION_SECRET
       GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET OAUTH_REDIRECT_URI
       FIRESTORE_PROJECT_ID DEFAULT_CALENDAR_ID MAX_DAILY_AI_CALLS].each do |key|
      bad = valid_env.merge(key => "   ")
      expect_config_error(bad, /#{key}/)
    end
  end

  it "fails boot when SESSION_SECRET is shorter than 64 bytes" do
    expect_config_error(valid_env.merge("SESSION_SECRET" => "a" * 63), /64 bytes/)
  end

  it "fails boot when TOKEN_ENCRYPTION_KEY is invalid base64 or wrong length" do
    expect_config_error(valid_env.merge("TOKEN_ENCRYPTION_KEY" => "not-base64!"), /base64/)

    short_key = Base64.strict_encode64("a" * 16)
    expect_config_error(valid_env.merge("TOKEN_ENCRYPTION_KEY" => short_key), /32 bytes/)
  end

  it "fails boot when ALLOWED_EMAILS has no valid emails or malformed entries" do
    expect_config_error(valid_env.merge("ALLOWED_EMAILS" => " , "), /at least one email/)

    expect_config_error(valid_env.merge("ALLOWED_EMAILS" => "not-an-email"), /invalid email/)
  end

  it "allows MAX_DAILY_AI_CALLS at the production bound of 50" do
    prod = prod_env("MAX_DAILY_AI_CALLS" => "50")
    expect(build_config(prod).production?).to be(true)
  end

  it "rejects MAX_DAILY_AI_CALLS above the production bound" do
    prod = prod_env("MAX_DAILY_AI_CALLS" => "50")

    expect_config_error(prod.merge("MAX_DAILY_AI_CALLS" => "51"), /cannot exceed 50/)
  end

  it "rejects a non-https OAUTH_REDIRECT_URI in production" do
    prod = prod_env("MAX_DAILY_AI_CALLS" => "50")

    expect_config_error(prod.merge("OAUTH_REDIRECT_URI" => "http://schoolbell.example.com/auth/callback"),
                        %r{https://})
  end

  it "rejects malformed redirect URIs" do
    expect_config_error(valid_env.merge("OAUTH_REDIRECT_URI" => "ftp://example.com"), /HTTP\(S\)/)

    expect_config_error(valid_env.merge("OAUTH_REDIRECT_URI" => "ht tp://bad"), /malformed/)
  end

  it "rejects invalid MAX_DAILY_AI_CALLS" do
    expect_config_error(valid_env.merge("MAX_DAILY_AI_CALLS" => "abc"), /positive integer/)

    expect_config_error(valid_env.merge("MAX_DAILY_AI_CALLS" => "0"), /> 0/)
  end

  it "rejects invalid RACK_ENV" do
    expect_config_error(valid_env.merge("RACK_ENV" => "preview"), /RACK_ENV/)
  end

  it "rejects invalid EXTRACTION_MODEL" do
    # OpenRouter needs the company as well as the model.
    ["gemini/../bad", "muse-ember-1.1", "/muse", "meta/"].each do |name|
      expect_config_error(valid_env.merge("EXTRACTION_MODEL" => name), /EXTRACTION_MODEL/)
    end
  end

  it "rejects invalid FIRESTORE_PREFIX" do
    expect_config_error(valid_env.merge("FIRESTORE_PREFIX" => "bad/prefix!"), /FIRESTORE_PREFIX/)
  end
end
