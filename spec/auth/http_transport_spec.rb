# frozen_string_literal: true

require "spec_helper"
require "faraday"
require_relative "../../lib/auth/http_transport"

RSpec.describe SchoolBell::Auth::PersistentHttpTransport do
  subject(:transport) { described_class.new }

  let(:keys_url) { "https://www.googleapis.com/oauth2/v3/certs" }
  let(:token_url) { "https://oauth2.googleapis.com/token" }

  before { described_class.clear_sessions! }
  after { described_class.clear_sessions! }

  it "returns status and body for GET and POST" do
    stub_request(:get, keys_url)
      .to_return(status: 200, body: '{"keys":[]}', headers: { "Content-Type" => "application/json" })
    stub_request(:post, token_url)
      .with(body: "grant_type=refresh_token", headers: { "Content-Type" => "application/x-www-form-urlencoded" })
      .to_return(status: 200, body: '{"access_token":"tok"}')

    got = transport.get(keys_url)
    post = transport.post(token_url, "grant_type=refresh_token",
                          { "Content-Type" => "application/x-www-form-urlencoded" })

    expect([got.status, got.body]).to eq([200, '{"keys":[]}'])
    expect([post.status, post.body]).to eq([200, '{"access_token":"tok"}'])
  end

  it "maps every network failure to a Faraday error" do
    failures = {
      "timeout" => [Timeout::Error.new("slow"), Faraday::TimeoutError],
      "ETIMEDOUT" => [Errno::ETIMEDOUT.new("timed out"), Faraday::TimeoutError],
      "ECONNREFUSED" => [Errno::ECONNREFUSED.new("refused"), Faraday::ConnectionFailed],
      "ECONNABORTED" => [Errno::ECONNABORTED.new("aborted"), Faraday::ConnectionFailed],
      "SSL" => [OpenSSL::SSL::SSLError.new("tls"), Faraday::SSLError],
      "IOError, twice" => [IOError.new("closed stream"), Faraday::ConnectionFailed]
    }

    results = failures.transform_values do |(error, _)|
      stub_request(:get, keys_url).to_raise(error)
      transport.get(keys_url)
    rescue Faraday::Error => e
      e.class
    end

    expect(results).to eq(failures.transform_values(&:last))
  end

  it "retries a GET once on a stale connection" do
    [Timeout::Error, IOError].each do |error|
      WebMock.reset!
      stub = stub_request(:get, keys_url).to_raise(error).then.to_return(status: 200, body: "{}")

      expect(transport.get(keys_url).status).to eq(200), error.name
      expect(stub).to have_been_requested.twice
    end
  end

  # Google may already have used up a sign-in code, so a second send would fail.
  it "never retries a POST" do
    { IOError => Faraday::ConnectionFailed, Timeout::Error => Faraday::TimeoutError }.each do |error, mapped|
      WebMock.reset!
      stub = stub_request(:post, token_url).to_raise(error)

      expect { transport.post(token_url, "a=b") }.to raise_error(mapped)
      expect(stub).to have_been_requested.once
    end
  end
end
