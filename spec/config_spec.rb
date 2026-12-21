# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/config"
require_relative "../lib/security/request_guard"

RSpec.describe SchoolBell::Config do
  let(:valid_env) do
    {
      "RACK_ENV" => "development",
      "GEMINI_MODEL" => "gemini-3.5-flash-lite",
      "GEMINI_API_KEY" => "key-123",
      "ALLOWED_EMAILS" => " Parent1@Household.Test , parent2@household.test ",
      "TOKEN_ENCRYPTION_KEY" => Base64.strict_encode64("a" * 32),
      "SESSION_SECRET" => "s" * 64,
      "GOOGLE_CLIENT_ID" => "client-id",
      "GOOGLE_CLIENT_SECRET" => "client-secret",
      "OAUTH_REDIRECT_URI" => "http://localhost:8080/auth/callback",
      "FIRESTORE_PROJECT_ID" => "schoolbell-dev",
      "FIRESTORE_PREFIX" => "staging_",
      "CALENDAR_TIMEZONE" => "Australia/Sydney",
      "DEFAULT_CALENDAR_ID" => "primary",
      "MAX_DAILY_GEMINI_CALLS" => "20"
    }
  end

  it "loads valid configuration and normalizes allowed_emails" do
    config = described_class.new(valid_env)

    expect(config.allowed_emails).to eq(["parent1@household.test", "parent2@household.test"])
    expect(config.token_encryption_key.bytesize).to eq(32)
    expect(config.max_daily_gemini_calls).to eq(20)
    expect(config.firestore_prefix).to eq("staging_")
    expect(config.trusted_proxy_hops).to eq(1)
    expect(config.allowed_newsletter_hosts).to eq([])
    expect(config.allowed_hosts).to eq([])
    expect(config.scanner_ban_enabled).to be(true)
    expect(config.gemini_decision_model).to eq("gemini-decision-2")
    expect(config.production?).to be(false)
  end

  it "reuses the shared host pattern for config and request guard" do
    expect(described_class::HOST_REGEX).to eq(SchoolBell::Security::RequestGuard::HOST_PATTERN)
  end

  it "preserves validation order so earlier env errors raise before invalid decision model" do
    env = valid_env.merge("GEMINI_API_KEY" => "  ", "GEMINI_DECISION_MODEL" => "bad/../model")

    expect { described_class.new(env) }
      .to raise_error(SchoolBell::ConfigError, /GEMINI_API_KEY/)
  end

  it "parses and validates GEMINI_DECISION_MODEL" do
    cfg = described_class.new(valid_env.merge("GEMINI_DECISION_MODEL" => "gemini-decision-1"))
    expect(cfg.gemini_decision_model).to eq("gemini-decision-1")

    expect { described_class.new(valid_env.merge("GEMINI_DECISION_MODEL" => "bad/../model")) }
      .to raise_error(SchoolBell::ConfigError, /GEMINI_DECISION_MODEL/)
  end

  it "parses ALLOWED_NEWSLETTER_HOSTS and requires it in production" do
    env = valid_env.merge("ALLOWED_NEWSLETTER_HOSTS" => " School.Example.EDU.AU , news.example.org ")
    cfg = described_class.new(env)
    expect(cfg.allowed_newsletter_hosts).to eq(["school.example.edu.au", "news.example.org"])

    expect { described_class.new(valid_env.merge("ALLOWED_NEWSLETTER_HOSTS" => "https://bad.example.com")) }
      .to raise_error(SchoolBell::ConfigError, /ALLOWED_NEWSLETTER_HOSTS/)

    prod_env = valid_env.merge(
      "RACK_ENV" => "production",
      "OAUTH_REDIRECT_URI" => "https://schoolbell.example.com/auth/callback"
    )
    expect { described_class.new(prod_env) }
      .to raise_error(SchoolBell::ConfigError, /ALLOWED_NEWSLETTER_HOSTS/)
  end

  it "parses ALLOWED_HOSTS and defaults to oauth_redirect_uri host in production" do
    cfg = described_class.new(valid_env.merge("ALLOWED_HOSTS" => " App.Example.COM , alt.example.com "))
    expect(cfg.allowed_hosts).to eq(["app.example.com", "alt.example.com"])

    prod_env = valid_env.merge(
      "RACK_ENV" => "production",
      "OAUTH_REDIRECT_URI" => "https://SchoolBell.Example.COM/auth/callback",
      "ALLOWED_NEWSLETTER_HOSTS" => "school.example.edu.au"
    )
    expect(described_class.new(prod_env).allowed_hosts).to eq(["schoolbell.example.com"])
  end

  it "parses SCANNER_BAN_ENABLED with default true" do
    expect(described_class.new(valid_env.merge("SCANNER_BAN_ENABLED" => "false")).scanner_ban_enabled).to be(false)
    expect(described_class.new(valid_env.merge("SCANNER_BAN_ENABLED" => "0")).scanner_ban_enabled).to be(false)
    expect(described_class.new(valid_env.merge("SCANNER_BAN_ENABLED" => "true")).scanner_ban_enabled).to be(true)
  end

  it "parses optional TRUSTED_PROXY_CIDRS and rejects invalid CIDRs" do
    cfg = described_class.new(valid_env.merge("TRUSTED_PROXY_CIDRS" => "10.0.0.0/8, 203.0.113.0/24"))
    expect(cfg.trusted_proxy_cidrs).to eq(["10.0.0.0/8", "203.0.113.0/24"])
    expect(described_class.new(valid_env).trusted_proxy_cidrs).to eq([])
    expect { described_class.new(valid_env.merge("TRUSTED_PROXY_CIDRS" => "not-a-cidr")) }
      .to raise_error(SchoolBell::ConfigError, /TRUSTED_PROXY_CIDRS/)
    expect { described_class.new(valid_env.merge("TRUSTED_PROXY_CIDRS" => "10.0.0.0/33")) }
      .to raise_error(SchoolBell::ConfigError, /TRUSTED_PROXY_CIDRS/)
  end

  it "requires TRUSTED_PROXY_CIDRS for multi-hop production proxy trust and validates timezones" do
    prod_env = valid_env.merge(
      "RACK_ENV" => "production",
      "OAUTH_REDIRECT_URI" => "https://schoolbell.example.com/auth/callback",
      "ALLOWED_NEWSLETTER_HOSTS" => "school.example.edu.au"
    )
    expect { described_class.new(prod_env.merge("TRUSTED_PROXY_HOPS" => "2")) }
      .to raise_error(SchoolBell::ConfigError, /TRUSTED_PROXY_CIDRS/)
    cfg = described_class.new(prod_env.merge("TRUSTED_PROXY_HOPS" => "2",
                                             "TRUSTED_PROXY_CIDRS" => "203.0.113.0/24"))
    expect(cfg.trusted_proxy_cidrs).to eq(["203.0.113.0/24"])
    expect { described_class.new(valid_env.merge("CALENDAR_TIMEZONE" => "Not/AZone")) }
      .to raise_error(SchoolBell::ConfigError, /CALENDAR_TIMEZONE/)
  end

  it "rejects malformed ALLOWED_HOSTS entries" do
    ["https://foo", "bad host", "*.example.com"].each do |bad|
      expect { described_class.new(valid_env.merge("ALLOWED_HOSTS" => bad)) }
        .to raise_error(SchoolBell::ConfigError, /ALLOWED_HOSTS/)
    end
  end

  it "parses TRUSTED_PROXY_HOPS and validates range 1..5" do
    expect(described_class.new(valid_env.merge("TRUSTED_PROXY_HOPS" => "2")).trusted_proxy_hops).to eq(2)
    expect(described_class.new(valid_env.merge("TRUSTED_PROXY_HOPS" => "5")).trusted_proxy_hops).to eq(5)

    %w[0 6 -1 abc].each do |bad|
      expect { described_class.new(valid_env.merge("TRUSTED_PROXY_HOPS" => bad)) }
        .to raise_error(SchoolBell::ConfigError, /TRUSTED_PROXY_HOPS/)
    end
  end

  it "fails boot when required env vars are missing or empty" do
    %w[GEMINI_API_KEY ALLOWED_EMAILS TOKEN_ENCRYPTION_KEY SESSION_SECRET
       GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET OAUTH_REDIRECT_URI
       FIRESTORE_PROJECT_ID DEFAULT_CALENDAR_ID MAX_DAILY_GEMINI_CALLS].each do |key|
      bad = valid_env.merge(key => "   ")
      expect { described_class.new(bad) }.to raise_error(SchoolBell::ConfigError, /#{key}/)
    end
  end

  it "fails boot when SESSION_SECRET is shorter than 64 bytes" do
    expect { described_class.new(valid_env.merge("SESSION_SECRET" => "a" * 63)) }
      .to raise_error(SchoolBell::ConfigError, /64 bytes/)
  end

  it "fails boot when TOKEN_ENCRYPTION_KEY is invalid base64 or wrong length" do
    expect { described_class.new(valid_env.merge("TOKEN_ENCRYPTION_KEY" => "not-base64!")) }
      .to raise_error(SchoolBell::ConfigError, /base64/)

    short_key = Base64.strict_encode64("a" * 16)
    expect { described_class.new(valid_env.merge("TOKEN_ENCRYPTION_KEY" => short_key)) }
      .to raise_error(SchoolBell::ConfigError, /32 bytes/)
  end

  it "fails boot when ALLOWED_EMAILS has no valid emails or malformed entries" do
    expect { described_class.new(valid_env.merge("ALLOWED_EMAILS" => " , ")) }
      .to raise_error(SchoolBell::ConfigError, /at least one email/)

    expect { described_class.new(valid_env.merge("ALLOWED_EMAILS" => "not-an-email")) }
      .to raise_error(SchoolBell::ConfigError, /invalid email/)
  end

  it "enforces production bounds on MAX_DAILY_GEMINI_CALLS and OAUTH_REDIRECT_URI" do
    prod_env = valid_env.merge(
      "RACK_ENV" => "production",
      "OAUTH_REDIRECT_URI" => "https://schoolbell.example.com/auth/callback",
      "ALLOWED_NEWSLETTER_HOSTS" => "school.example.edu.au",
      "MAX_DAILY_GEMINI_CALLS" => "50"
    )
    expect(described_class.new(prod_env).production?).to be(true)

    expect { described_class.new(prod_env.merge("MAX_DAILY_GEMINI_CALLS" => "51")) }
      .to raise_error(SchoolBell::ConfigError, /cannot exceed 50/)

    expect { described_class.new(prod_env.merge("OAUTH_REDIRECT_URI" => "http://schoolbell.example.com/auth/callback")) }
      .to raise_error(SchoolBell::ConfigError, %r{https://})
  end

  it "rejects malformed redirect URIs and non-positive MAX_DAILY_GEMINI_CALLS" do
    expect { described_class.new(valid_env.merge("OAUTH_REDIRECT_URI" => "ftp://example.com")) }
      .to raise_error(SchoolBell::ConfigError, /HTTP\(S\)/)

    expect { described_class.new(valid_env.merge("OAUTH_REDIRECT_URI" => "ht tp://bad")) }
      .to raise_error(SchoolBell::ConfigError, /malformed/)

    expect { described_class.new(valid_env.merge("MAX_DAILY_GEMINI_CALLS" => "abc")) }
      .to raise_error(SchoolBell::ConfigError, /positive integer/)

    expect { described_class.new(valid_env.merge("MAX_DAILY_GEMINI_CALLS" => "0")) }
      .to raise_error(SchoolBell::ConfigError, /> 0/)
  end

  it "rejects invalid RACK_ENV, GEMINI_MODEL, and FIRESTORE_PREFIX" do
    expect { described_class.new(valid_env.merge("RACK_ENV" => "staging")) }
      .to raise_error(SchoolBell::ConfigError, /RACK_ENV/)

    expect { described_class.new(valid_env.merge("GEMINI_MODEL" => "gemini/../bad")) }
      .to raise_error(SchoolBell::ConfigError, /GEMINI_MODEL/)

    expect { described_class.new(valid_env.merge("FIRESTORE_PREFIX" => "bad/prefix!")) }
      .to raise_error(SchoolBell::ConfigError, /FIRESTORE_PREFIX/)
  end
end
