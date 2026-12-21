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
