# frozen_string_literal: true

require "spec_helper"
require "stringio"
require_relative "../../lib/security/log_redactor"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::LogRedactor do
  include RackMiddlewareHelpers

  let(:io) { StringIO.new }
  let(:logger) { described_class.new(io: io) }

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

    parsed = parsed_json(io.string)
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

    lines = io.string.lines.map { |l| JSON.parse(l) }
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

    parsed = JSON.parse(io.string)
    expect(parsed["detail"]).to eq("Bearer [REDACTED_TOKEN] for [REDACTED_EMAIL]")
    expect(parsed["count"]).to eq(3)
  end

  it "redacts OAuth/API keys and Google token patterns" do
    logger.info(
      event: "oauth_debug",
      message: "key=AIzaSyDummyKey1234567890abcdef tok=ya29.a0AfH6SMBx123",
      code: "c1",
      code_verifier: "v1",
      state: "s1",
      nonce: "n1",
      api_key: "k1",
      encrypted_refresh_token: { ciphertext: "ct" }
    )

    parsed = JSON.parse(io.string)
    expect(parsed["message"]).to eq("key=[REDACTED_API_KEY] tok=[REDACTED_TOKEN]")
    %w[code code_verifier state nonce api_key encrypted_refresh_token].each do |key|
      expect(parsed[key]).to eq("[REDACTED]")
    end
  end

  it "scrubs invalid UTF-8 strings, keys, and event names before redaction and JSON generation" do
    invalid = "bad\xFFvalue".dup.force_encoding(Encoding::UTF_8)
    logger.warn(event: "event\xFF#{invalid}", message: invalid, "key\xFF" => invalid)

    parsed = JSON.parse(io.string)
    expect(parsed["event"]).to include("badvalue")
    expect(parsed["message"]).to eq("badvalue")
    expect(parsed).to have_key("key")
  end

  it "does not raise when the IO fails and falls back to stderr" do
    failing_io = Object.new
    def failing_io.puts(*)
      raise Errno::EPIPE, "broken pipe"
    end
    failing_logger = described_class.new(io: failing_io)

    original_stderr = $stderr
    $stderr = StringIO.new
    begin
      expect { failing_logger.info(event: "evt", message: "hello") }.not_to raise_error
      expect($stderr.string).to include('"event":"evt"')
    ensure
      $stderr = original_stderr
    end
  end

  it "does not raise when the IO is stderr itself and fails" do
    failing_stderr = Object.new
    def failing_stderr.puts(*)
      raise IOError, "closed stream"
    end

    def failing_stderr.write(*)
      raise IOError, "closed stream"
    end

    original_stderr = $stderr
    $stderr = failing_stderr
    begin
      stderr_logger = described_class.new(io: $stderr)
      expect { stderr_logger.info(event: "evt", message: "hello") }.not_to raise_error
    ensure
      $stderr = original_stderr
    end
  end

  it "emits one parseable line for cyclic payloads without raising" do
    cyclic = { name: "loop" }
    cyclic[:self] = cyclic

    expect { logger.info(event: "cyclic", message: "m", payload: cyclic) }.not_to raise_error

    parsed = JSON.parse(io.string)
    expect(parsed["payload"]["name"]).to eq("loop")
    expect(parsed["payload"]["self"]).to eq("[CIRCULAR]")
  end

  it "still emits shared (non-cyclic) references twice" do
    shared = { a: 1 }

    logger.info(event: "dag", message: "m", one: shared, two: shared)

    parsed = JSON.parse(io.string)
    expect(parsed["one"]).to eq({ "a" => 1 })
    expect(parsed["two"]).to eq({ "a" => 1 })
  end

  it "truncates deeply nested payloads instead of raising a nesting error" do
    deep = "leaf"
    150.times { deep = [deep] }

    expect { logger.info(event: "deep", message: "m", payload: deep) }.not_to raise_error

    parsed = JSON.parse(io.string)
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

    lines = io.string.lines.map { |line| JSON.parse(line) }
    expect(io.string).to include("[TRUNCATED]")
    expect(lines.last["payload"]).to eq(["[CIRCULAR]"])
  end

  it "transcodes non-UTF-8 encoded strings instead of raising a compatibility error" do
    utf16 = "café token".encode(Encoding::UTF_16LE)

    expect { logger.info(event: "enc", message: utf16, detail: utf16) }.not_to raise_error

    parsed = JSON.parse(io.string)
    expect(parsed["message"]).to eq("café token")
    expect(parsed["detail"]).to eq("café token")
  end

  it "redacts event and request_id values through the same value patterns" do
    logger.info(
      event: "Bearer ya29.secret-token",
      message: "m",
      request_id: "parent@schoolbell.test"
    )

    parsed = JSON.parse(io.string)
    expect(parsed["event"]).not_to include("ya29.secret-token")
    expect(parsed["request_id"]).not_to include("parent@schoolbell.test")
  end

  it "canonicalizes keys for redaction comparison without renaming emitted keys" do
    logger.info(
      event: "keys",
      message: "m",
      "AccessToken" => "tok-1",
      "access-token" => "tok-2",
      nested: { user_sub: "sub-123", sub: "sub-456", "client.secret" => "tok-3" }
    )

    parsed = JSON.parse(io.string)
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

    parsed = JSON.parse(io.string)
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

    parsed = JSON.parse(io.string)
    expect(parsed["negative"]).to eq("-Infinity")
    expect(parsed["positive"]).to eq("Infinity")
    expect(parsed["nan"]).to eq("NaN")
    expect(parsed["normal"]).to eq(1.5)
  end
end
