# frozen_string_literal: true

require "spec_helper"
require "logger"
require "stringio"
require_relative "../../lib/security/body_size_limiter"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::BodySizeLimiter do
  include RackMiddlewareHelpers

  let(:inner_app) do
    lambda do |env|
      body = env["rack.input"] ? env["rack.input"].read : ""
      [200, { "content-type" => "text/plain" }, [body]]
    end
  end

  let(:max_bytes) { 1024 }
  let(:middleware) { described_class.new(inner_app, max_bytes: max_bytes) }

  # rubocop:disable-next Lint/ConstantDefinitionInBlock
  ShortReadingIO = Class.new do
    def initialize(body)
      @body = body
      @pos = 0
    end

    def read(length = nil)
      amount = [length || 8, 8].min
      chunk = @body.byteslice(@pos, amount)
      @pos += chunk.bytesize if chunk
      chunk
    end
  end

  def body_env(method, body, content_length: nil)
    input = body.is_a?(String) ? StringIO.new(body) : body
    env = rack_env("REQUEST_METHOD" => method, "rack.input" => input)
    env["CONTENT_LENGTH"] = content_length unless content_length.nil?
    env
  end

  it "defaults MAX_BYTES to 64 KiB" do
    expect(described_class::MAX_BYTES).to eq(64 * 1024)
  end

  it "passes through bodyless GET, HEAD, and OPTIONS requests untouched" do
    %w[GET HEAD OPTIONS].each do |method|
      env = body_env(method, "x" * (max_bytes + 10), content_length: (max_bytes + 10).to_s)
      status, = middleware.call(env)
      expect(status).to eq(200)
    end
  end

  it "rejects CONTENT_LENGTH > max_bytes immediately with 413" do
    env = body_env("POST", "a", content_length: (max_bytes + 1).to_s)
    status, headers, body = middleware.call(env)

    expect(status).to eq(413)
    expect(headers["content-type"]).to eq("text/plain")
    expect(body.join).to include("Payload Too Large")
  end

  it "rejects chunked/streaming bodies exceeding max_bytes with 413" do
    env = body_env("POST", "a" * (max_bytes + 1))
    status, headers, body = middleware.call(env)

    expect(status).to eq(413)
    expect(headers["content-type"]).to eq("text/plain")
    expect(body.join).to include("Payload Too Large")
  end

  it "allows bodies at or below max_bytes and replaces rack.input with a rewound StringIO" do
    payload = "b" * max_bytes
    env = body_env("POST", payload, content_length: max_bytes.to_s)
    status, _, body = middleware.call(env)

    expect(status).to eq(200)
    expect(body.join).to eq(payload)
    expect(env["rack.input"]).to be_a(StringIO)
  end

  it "enforces limits for PUT, PATCH, and DELETE methods" do
    %w[PUT PATCH DELETE].each do |method|
      env = body_env(method, "c" * (max_bytes + 1))
      status, = middleware.call(env)
      expect(status).to eq(413)
    end
  end

  it "passes through POST requests without rack.input" do
    status, = middleware.call({ "REQUEST_METHOD" => "POST" })
    expect(status).to eq(200)
  end

  it "loop-reads bounded chunks from a short-reading IO until the full body is buffered" do
    small_env = body_env("POST", ShortReadingIO.new("b" * 500))
    status, _, body = middleware.call(small_env)
    expect(status).to eq(200)
    expect(body.join).to eq("b" * 500)

    large_env = body_env("POST", ShortReadingIO.new("a" * 2000))
    status, = middleware.call(large_env)
    expect(status).to eq(413)
  end

  it "returns 400 instead of raising when the body IO fails" do
    [IOError, Errno::EPIPE].each do |error_class|
      failing_io = Object.new
      failing_io.define_singleton_method(:read) { |*_args| raise error_class, "io boom" }
      env = body_env("POST", failing_io)

      status, _, body = middleware.call(env)

      expect(status).to eq(400)
      expect(body.join).to eq("Bad Request")
    end
  end

  it "deep-freezes the shared PAYLOAD_TOO_LARGE response and returns a dup on rejection" do
    expect(described_class::PAYLOAD_TOO_LARGE).to be_frozen
    expect(described_class::PAYLOAD_TOO_LARGE[1]).to be_frozen
    expect(described_class::PAYLOAD_TOO_LARGE[2]).to be_frozen

    env = body_env("POST", "a", content_length: (max_bytes + 1).to_s)
    _status, headers, _body = middleware.call(env)

    headers["x-pollution"] = "1"
    expect(described_class::PAYLOAD_TOO_LARGE[1].keys).to eq(["content-type"])
  end

  it "still rejects with 413 when the logger raises" do
    logger = raising_logger(:warn)
    logged_middleware = described_class.new(inner_app, max_bytes: max_bytes, logger: logger)
    env = body_env("POST", "a", content_length: (max_bytes + 1).to_s)

    status, = logged_middleware.call(env)

    expect(status).to eq(413)
  end

  it "logs body_too_large when logger is provided" do
    logger = instance_double(Logger, warn: nil)
    logged_middleware = described_class.new(inner_app, max_bytes: max_bytes, logger: logger)
    env = body_env("POST", "a", content_length: (max_bytes + 1).to_s).merge("PATH_INFO" => "/newsletters")
    status, = logged_middleware.call(env)

    expect(status).to eq(413)
    expect(logger).to have_received(:warn)
      .with(hash_including(event: "body_too_large", method: "POST", path: "/newsletters"))
  end
end
