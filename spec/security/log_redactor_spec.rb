# frozen_string_literal: true

require "spec_helper"
require "stringio"
require_relative "../../lib/security/log_redactor"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::LogRedactor do
  include RackMiddlewareHelpers

  let(:io) { StringIO.new }
  let(:logger) { described_class.new(io: io) }

  def parsed(text = io.string)
    parsed_json(text)
  end

  def parsed_lines(text = io.string)
    text.lines.map { |line| parsed_json(line) }
  end

  def failing_io(*methods, error:)
    Object.new.tap do |failing|
      methods.each do |meth|
        failing.define_singleton_method(meth) { |*_args| raise error, "io failure" }
      end
    end
  end

  def with_stderr(io)
    original_stderr = $stderr
    $stderr = io
    yield
  ensure
    $stderr = original_stderr
  end

  it "emits structured JSON and redacts emails, tokens, and sensitive keys" do
    logger.info(
      event: "auth_attempt",
      message: "Login for parent1@household.test with Bearer secret-token-123",
      request_id: "req-1",
      user_sub: "google-sub-12345",
      authorized: true,
      email: "parent1@household.test",
      nested: { access_token: "ya29.secret", notes: ["contact parent2@household.test"] }
    )

    parsed = parsed(io.string)
    expect(parsed["severity"]).to eq("INFO")
    expect(parsed["event"]).to eq("auth_attempt")
    expect(parsed["request_id"]).to eq("req-1")
    expect(parsed["user_sub_hash"]).to eq(described_class.hash_sub("google-sub-12345"))
    expect(parsed["authorized"]).to be(true)
    expect(parsed["email"]).to eq("[REDACTED]")
    expect(parsed["nested"]["access_token"]).to eq("[REDACTED]")
    expect(parsed["nested"]["notes"]).to eq(["contact [REDACTED_EMAIL]"])
    expect(parsed["message"]).not_to include("parent1@household.test")
    expect(parsed["message"]).not_to include("secret-token-123")
  end

  it "supports warn and error severities and nil sub hashing" do
    logger.warn(event: "quota_high", message: "80% reached")
    logger.error(event: "fetch_failed", message: "timeout")

    lines = parsed_lines
    expect(lines.map { |l| l["severity"] }).to eq(%w[WARNING ERROR])
    expect(described_class.hash_sub(nil)).to be_nil
    expect(described_class.hash_sub("")).to be_nil
  end

  it "redacts emails and Bearer tokens inside non-String objects like Exceptions" do
    logger.error(
      event: "sync_failed",
      message: "failed",
      detail: StandardError.new("Bearer secret123 for parent@school.test"),
      count: 3
    )

    parsed = parsed(io.string)
    expect(parsed["detail"]).to eq("Bearer [REDACTED_TOKEN] for [REDACTED_EMAIL]")
    expect(parsed["count"]).to eq(3)
  end

  it "redacts OAuth/API keys and Google token patterns" do
    # Made-up keys, put together here so that the secret scan doesn't take them for real ones.
    google = %w[AIza SyDummyKey1234567890abcdef].join
    openrouter = ["sk-or-v1", "0123456789abcdef" * 2].join("-")
    logger.info(
      event: "oauth_debug",
      message: "key=#{google} or #{openrouter} tok=ya29.a0AfH6SMBx123",
      code: "c1",
      code_verifier: "v1",
      state: "s1",
      nonce: "n1",
      api_key: "k1",
      encrypted_refresh_token: { ciphertext: "ct" }
    )

    parsed = parsed(io.string)
    expect(parsed["message"]).to eq("key=[REDACTED_API_KEY] or [REDACTED_API_KEY] tok=[REDACTED_TOKEN]")
    %w[code code_verifier state nonce api_key encrypted_refresh_token].each do |key|
      expect(parsed[key]).to eq("[REDACTED]")
    end
  end

  it "scrubs invalid UTF-8 strings, keys, and event names before redaction and JSON generation" do
    invalid = "bad\xFFvalue".dup.force_encoding(Encoding::UTF_8)
    logger.warn(event: "event\xFF#{invalid}", message: invalid, "key\xFF" => invalid)

    parsed = parsed(io.string)
    expect(parsed["event"]).to include("badvalue")
    expect(parsed["message"]).to eq("badvalue")
    expect(parsed).to have_key("key")
  end

  it "does not raise when the IO fails and falls back to stderr" do
    failing_logger = described_class.new(io: failing_io(:puts, error: Errno::EPIPE))

    stderr_io = StringIO.new
    with_stderr(stderr_io) do
      expect { failing_logger.info(event: "evt", message: "hello") }.not_to raise_error
    end
    expect(stderr_io.string).to include('"event":"evt"')
  end

  it "does not raise when the IO is stderr itself and fails" do
    failing_stderr = failing_io(:puts, :write, error: IOError)

    with_stderr(failing_stderr) do
      stderr_logger = described_class.new(io: $stderr)
      expect { stderr_logger.info(event: "evt", message: "hello") }.not_to raise_error
    end
  end

  it "emits one parseable line for cyclic payloads without raising" do
    cyclic = { name: "loop" }
    cyclic[:self] = cyclic

    expect { logger.info(event: "cyclic", message: "m", payload: cyclic) }.not_to raise_error

    parsed = parsed(io.string)
    expect(parsed["payload"]["name"]).to eq("loop")
    expect(parsed["payload"]["self"]).to eq("[CIRCULAR]")
  end

  it "still emits shared (non-cyclic) references twice" do
    shared = { a: 1 }

    logger.info(event: "dag", message: "m", one: shared, two: shared)

    parsed = parsed(io.string)
    expect(parsed["one"]).to eq({ "a" => 1 })
    expect(parsed["two"]).to eq({ "a" => 1 })
  end

  it "truncates deeply nested payloads instead of raising a nesting error" do
    deep = "leaf"
    150.times { deep = [deep] }

    expect { logger.info(event: "deep", message: "m", payload: deep) }.not_to raise_error

    parsed = parsed(io.string)
    expect(io.string).to include("[TRUNCATED]")
    expect(parsed["event"]).to eq("deep")
  end

  it "truncates deep hashes and marks cyclic arrays" do
    deep_hash = "leaf"
    60.times { deep_hash = { a: deep_hash } }
    cyclic_array = []
    cyclic_array << cyclic_array

    expect do
      logger.info(event: "deep_hash", message: "m", payload: deep_hash)
      logger.info(event: "cyclic_array", message: "m", payload: cyclic_array)
    end.not_to raise_error

    lines = parsed_lines
    expect(io.string).to include("[TRUNCATED]")
    expect(lines.last["payload"]).to eq(["[CIRCULAR]"])
  end

  it "transcodes non-UTF-8 encoded strings instead of raising a compatibility error" do
    utf16 = "café token".encode(Encoding::UTF_16LE)

    expect { logger.info(event: "enc", message: utf16, detail: utf16) }.not_to raise_error

    parsed = parsed(io.string)
    expect(parsed["message"]).to eq("café token")
    expect(parsed["detail"]).to eq("café token")
  end

  it "redacts event and request_id values through the same value patterns" do
    logger.info(
      event: "Bearer ya29.secret-token",
      message: "m",
      request_id: "parent@schoolbell.test"
    )

    parsed = parsed(io.string)
    expect(parsed["event"]).not_to include("ya29.secret-token")
    expect(parsed["request_id"]).not_to include("parent@schoolbell.test")
  end

  it "keeps query/KV secret pattern sources byte-identical over the shared 11-name base" do
    expect(described_class::BASE_SECRET_NAMES).to eq(
      %w[access_token refresh_token id_token api_key code_verifier state nonce token key secret password]
    )
    expect(described_class::BASE_SECRET_NAMES).to be_frozen
    expect(described_class::QUERY_SECRET_PATTERN.source).to eq(
      "([?&](?:access_token|refresh_token|id_token|api_key|code|code_verifier|" \
      "state|nonce|token|key|secret|password)=)(?!\\[REDACTED)[^&\\s]+"
    )
    expect(described_class::CREDENTIAL_KV_PATTERN.source).to eq(
      "\\b(access_token|refresh_token|id_token|api_key|client_secret|code_verifier|" \
      "password|secret|token|nonce|state|key)\\s*=\\s*(?!\\[REDACTED)[^\\s&,;]+"
    )
  end

  it "redacts KV client_secret while leaving benign bare code pairs intact" do
    logger.info(event: "kv", message: "client_secret=sekrit9 code=200 ok=1")

    parsed = parsed(io.string)
    expect(parsed["message"]).to include("client_secret=[REDACTED]")
    expect(parsed["message"]).to include("code=200")
    expect(parsed["message"]).not_to include("sekrit9")
  end

  it "canonicalizes keys for redaction comparison without renaming emitted keys" do
    logger.info(
      event: "keys",
      message: "m",
      "AccessToken" => "tok-1",
      "access-token" => "tok-2",
      nested: { user_sub: "sub-123", sub: "sub-456", "client.secret" => "tok-3" }
    )

    parsed = parsed(io.string)
    expect(parsed["AccessToken"]).to eq("[REDACTED]")
    expect(parsed["access-token"]).to eq("[REDACTED]")
    expect(parsed["nested"]["user_sub"]).to eq("[REDACTED]")
    expect(parsed["nested"]["sub"]).to eq("[REDACTED]")
    expect(parsed["nested"]["client.secret"]).to eq("[REDACTED]")
  end

  it "redacts URL query secrets and credential KV pairs while preserving benign code/ok pairs" do
    logger.info(
      event: "url",
      message: "GET https://app.test/cb?token=sekrit&code=authcode99&next=/ok " \
               "access_token=abc123 password=hunter2 code=200 ok=1"
    )

    parsed = parsed(io.string)
    expect(parsed["message"]).not_to include("sekrit")
    expect(parsed["message"]).not_to include("authcode99")
    expect(parsed["message"]).not_to include("abc123")
    expect(parsed["message"]).not_to include("hunter2")
    expect(parsed["message"]).to include("next=/ok")
    expect(parsed["message"]).to include("code=200")
    expect(parsed["message"]).to include("ok=1")
  end

  it "serializes non-finite numeric fields as strings instead of raising JSON errors" do
    logger.info(
      event: "score",
      message: "dropped",
      negative: -Float::INFINITY,
      positive: Float::INFINITY,
      nan: Float::NAN,
      normal: 1.5
    )

    parsed = parsed(io.string)
    expect(parsed["negative"]).to eq("-Infinity")
    expect(parsed["positive"]).to eq("Infinity")
    expect(parsed["nan"]).to eq("NaN")
    expect(parsed["normal"]).to eq(1.5)
  end
end
