# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/config"
require_relative "support/test_env"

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

  it "reads a DECISION_MODEL" do
    cfg = build_config(valid_env.merge("DECISION_MODEL" => "google/gemini-decision-1"))
    expect(cfg.decision_model).to eq("google/gemini-decision-1")
  end

  it "parses ALLOWED_NEWSLETTER_HOSTS" do
    env = valid_env.merge("ALLOWED_NEWSLETTER_HOSTS" => " School.Example.EDU.AU , news.example.org ")
    expect(build_config(env).allowed_newsletter_hosts).to eq(["school.example.edu.au", "news.example.org"])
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
  end

  it "canonicalizes a trailing-dot OAuth redirect host instead of silently disabling host checks" do
    prod = prod_env("OAUTH_REDIRECT_URI" => "https://schoolbell.example.com./auth/callback")
    expect(build_config(prod).allowed_hosts).to eq(["schoolbell.example.com"])
  end

  it "parses SCANNER_BAN_ENABLED with default true" do
    read = %w[false 0 true 1].to_h do |value|
      [value, build_config(valid_env.merge("SCANNER_BAN_ENABLED" => value)).scanner_ban_enabled]
    end

    expect(read).to eq("false" => false, "0" => false, "true" => true, "1" => true)
  end

  it "parses optional TRUSTED_PROXY_CIDRS" do
    cfg = build_config(valid_env.merge("TRUSTED_PROXY_CIDRS" => "10.0.0.0/8, 203.0.113.0/24"))
    expect(cfg.trusted_proxy_cidrs).to eq(["10.0.0.0/8", "203.0.113.0/24"])
    expect(build_config.trusted_proxy_cidrs).to eq([])
  end

  it "takes TRUSTED_PROXY_CIDRS in production" do
    cfg = build_config(prod_env("TRUSTED_PROXY_HOPS" => "2"))
    expect(cfg.trusted_proxy_cidrs).to eq(["203.0.113.0/24"])
  end

  it "parses TRUSTED_PROXY_HOPS up to 5" do
    expect(build_config(valid_env.merge("TRUSTED_PROXY_HOPS" => "2")).trusted_proxy_hops).to eq(2)
    expect(build_config(valid_env.merge("TRUSTED_PROXY_HOPS" => "5")).trusted_proxy_hops).to eq(5)
  end

  it "fails boot when required env vars are missing or empty" do
    %w[OPENROUTER_API_KEY ALLOWED_EMAILS TOKEN_ENCRYPTION_KEY SESSION_SECRET
       GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET OAUTH_REDIRECT_URI
       FIRESTORE_PROJECT_ID DEFAULT_CALENDAR_ID MAX_DAILY_AI_CALLS].each do |key|
      bad = valid_env.merge(key => "   ")
      expect_config_error(bad, /#{key}/)
    end
  end

  # The setting, a bad value and part of the message.
  def rejected_values
    [
      ["DECISION_MODEL", "bad/../model", /DECISION_MODEL/],
      # OpenRouter needs the company as well as the model.
      *["gemini/../bad", "muse-ember-1.1", "/muse", "meta/"].map do |name|
        ["EXTRACTION_MODEL", name, /EXTRACTION_MODEL/]
      end,
      ["ALLOWED_NEWSLETTER_HOSTS", "https://bad.example.com", /ALLOWED_NEWSLETTER_HOSTS/],
      ["ALLOWED_HOSTS", "https://foo", /ALLOWED_HOSTS/],
      ["ALLOWED_HOSTS", "bad host", /ALLOWED_HOSTS/],
      ["ALLOWED_HOSTS", "*.example.com", /ALLOWED_HOSTS/],
      ["ALLOWED_HOSTS", "app.example.com..", /ALLOWED_HOSTS/],
      ["OAUTH_REDIRECT_URI", "https://bad_host.example.com/cb", /OAUTH_REDIRECT_URI/],
      ["OAUTH_REDIRECT_URI", "ftp://example.com", /HTTP\(S\)/],
      ["OAUTH_REDIRECT_URI", "ht tp://bad", /malformed/],
      *["flase", "yes", ""].map { |value| ["SCANNER_BAN_ENABLED", value, /SCANNER_BAN_ENABLED/] },
      ["TRUSTED_PROXY_CIDRS", "not-a-cidr", /TRUSTED_PROXY_CIDRS/],
      ["TRUSTED_PROXY_CIDRS", "10.0.0.0/33", /TRUSTED_PROXY_CIDRS/],
      *%w[0 6 -1 abc].map { |hops| ["TRUSTED_PROXY_HOPS", hops, /TRUSTED_PROXY_HOPS/] },
      ["CALENDAR_TIMEZONE", "Not/AZone", /CALENDAR_TIMEZONE/],
      ["SESSION_SECRET", "a" * 63, /64 bytes/],
      ["TOKEN_ENCRYPTION_KEY", "not-base64!", /base64/],
      ["TOKEN_ENCRYPTION_KEY", Base64.strict_encode64("a" * 16), /32 bytes/],
      ["ALLOWED_EMAILS", " , ", /at least one email/],
      ["ALLOWED_EMAILS", "not-an-email", /invalid email/],
      ["MAX_DAILY_AI_CALLS", "abc", /positive integer/],
      ["MAX_DAILY_AI_CALLS", "0", /> 0/],
      ["RACK_ENV", "preview", /RACK_ENV/],
      ["FIRESTORE_PREFIX", "bad/prefix!", /FIRESTORE_PREFIX/]
    ]
  end

  def refusal(env)
    build_config(env)
    :accepted
  rescue SchoolBell::ConfigError => e
    e.message
  end

  def expect_refusals(env, rows)
    results = rows.to_h { |setting, value, _| [[setting, value], refusal(env.merge(setting => value).compact)] }

    expect(results).to match(rows.to_h { |setting, value, message| [[setting, value], a_string_matching(message)] })
  end

  it "rejects bad values" do
    expect_refusals(valid_env, rejected_values)
  end

  it "rejects what only production refuses" do
    # A nil value leaves the setting out.
    expect_refusals(prod_env, [
                      ["ALLOWED_NEWSLETTER_HOSTS", nil, /ALLOWED_NEWSLETTER_HOSTS/],
                      ["TRUSTED_PROXY_CIDRS", nil, /TRUSTED_PROXY_CIDRS/],
                      ["OAUTH_REDIRECT_URI", "http://schoolbell.example.com/auth/callback", %r{https://}]
                    ])
    expect_config_error(prod_env("TRUSTED_PROXY_HOPS" => "2").except("TRUSTED_PROXY_CIDRS"), /TRUSTED_PROXY_CIDRS/)
  end

  it "allows 50 AI calls a day in production and refuses 51" do
    expect(build_config(prod_env("MAX_DAILY_AI_CALLS" => "50")).production?).to be(true)
    expect_config_error(prod_env("MAX_DAILY_AI_CALLS" => "51"), /cannot exceed 50/)
  end
end
