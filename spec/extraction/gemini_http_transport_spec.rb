# frozen_string_literal: true

require "json"
require "spec_helper"
require_relative "../../lib/extraction/gemini_http_transport"
require_relative "../support/gemini_http_client"

RSpec.describe SchoolBell::Extraction::GeminiHttpTransport do
  include GeminiHttpClientSpecHelpers

  let(:path) { "/v1beta/models/test:generateContent" }
  let(:payload) { { a: 1 } }
  let(:read_timeout) { 60 }

  def test_connection(&)
    faraday_test_connection(
      base_url: described_class::BASE_URL, open_timeout: described_class::OPEN_TIMEOUT,
      read_timeout: read_timeout, &
    )
  end

  def build_transport(connection:)
    described_class.new(api_key: "test-key", read_timeout: read_timeout, connection: connection)
  end

  it "bounds the whole POST by remaining_budget instead of per-phase timeouts alone" do
    # Each phase is shorter than the per-phase cap, but together they exceed
    # the total budget: only a whole-POST timeout can stop this.
    request_options = Struct.new(:open_timeout, :timeout).new
    request = Struct.new(:options, :headers, :body).new(request_options, {}, nil)
    response = Struct.new(:status, :body).new(200, '{"ok":true}')
    conn = Object.new
    conn.define_singleton_method(:post) do |_path, &block|
      sleep 0.04 # connect phase
      block.call(request)
      sleep 0.04 # generation/read phase
      response
    end
    transport = build_transport(connection: conn)

    expect do
      transport.post_gemini_json(path: path, payload: payload, remaining_budget: 0.05)
    end.to raise_error(described_class::TimeoutFailure)
  end

  it "raises TimeoutFailure without touching the connection when the budget is already exhausted" do
    conn = Object.new
    conn.define_singleton_method(:post) { |*_args, **_kwargs| raise "connection must not be called" }
    transport = build_transport(connection: conn)

    expect do
      transport.post_gemini_json(path: path, payload: payload, remaining_budget: 0)
    end.to raise_error(described_class::TimeoutFailure, /timed out/)
    expect do
      transport.post_gemini_json(path: path, payload: payload, remaining_budget: -1.0)
    end.to raise_error(described_class::TimeoutFailure, /timed out/)
  end

  it "returns the response when the POST finishes within remaining_budget" do
    conn = test_connection do |stub|
      stub.post(path) do |_env|
        [200, { "Content-Type" => "application/json" }, '{"ok":true}']
      end
    end
    transport = build_transport(connection: conn)

    response = transport.post_gemini_json(path: path, payload: payload, remaining_budget: 5.0)
    expect(response.status).to eq(200)
    expect(response.body).to eq('{"ok":true}')
  end

  it "caps open and read timeouts at the remaining budget" do
    captured_options = nil
    conn = test_connection do |stub|
      stub.post(path) do |env|
        captured_options = env.request
        [200, { "Content-Type" => "application/json" }, '{"ok":true}']
      end
    end
    transport = build_transport(connection: conn)

    transport.post_gemini_json(path: path, payload: payload, remaining_budget: 5.0)
    expect(captured_options.open_timeout).to eq(5.0)
    expect(captured_options.timeout).to eq(5.0)
  end
end
