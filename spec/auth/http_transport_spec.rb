# frozen_string_literal: true

require "spec_helper"
require "faraday"
require_relative "../../lib/auth/http_transport"

RSpec.describe SchoolBell::Auth::PersistentHttpTransport do
  subject(:transport) { described_class.new }

  before { described_class.clear_sessions! }
  after { described_class.clear_sessions! }

  it "returns status and body for GET and POST" do
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs")
      .to_return(status: 200, body: '{"keys":[]}', headers: { "Content-Type" => "application/json" })
    stub_request(:post, "https://oauth2.googleapis.com/token")
      .with(body: "grant_type=refresh_token", headers: { "Content-Type" => "application/x-www-form-urlencoded" })
      .to_return(status: 200, body: '{"access_token":"tok"}')

    expect(transport.get("https://www.googleapis.com/oauth2/v3/certs").status).to eq(200)
    expect(transport.get("https://www.googleapis.com/oauth2/v3/certs").body).to eq('{"keys":[]}')
    post = transport.post(
      "https://oauth2.googleapis.com/token", "grant_type=refresh_token",
      { "Content-Type" => "application/x-www-form-urlencoded" }
    )
    expect(post.status).to eq(200)
    expect(post.body).to eq('{"access_token":"tok"}')
  end

  it "maps timeouts to Faraday::TimeoutError" do
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_timeout

    expect { transport.get("https://www.googleapis.com/oauth2/v3/certs") }
      .to raise_error(Faraday::TimeoutError)
  end

  it "maps connection failures to Faraday::ConnectionFailed" do
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_raise(Errno::ECONNREFUSED.new("refused"))

    expect { transport.get("https://www.googleapis.com/oauth2/v3/certs") }
      .to raise_error(Faraday::ConnectionFailed)
  end

  it "retries a GET once on a stale-connection failure" do
    calls = [0]
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_return do |_req|
      calls[0] += 1
      raise Timeout::Error if calls[0] == 1

      { status: 200, body: '{"keys":[]}' }
    end

    expect(transport.get("https://www.googleapis.com/oauth2/v3/certs").status).to eq(200)
    expect(calls[0]).to eq(2)
  end

  it "retries a GET once on IOError (stale connection) and maps it to Faraday::ConnectionFailed when exhausted" do
    calls = [0]
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_return do |_req|
      calls[0] += 1
      raise IOError, "closed stream" if calls[0] == 1

      { status: 200, body: '{"keys":[]}' }
    end

    expect(transport.get("https://www.googleapis.com/oauth2/v3/certs").status).to eq(200)
    expect(calls[0]).to eq(2)

    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_raise(IOError.new("closed stream"))
    expect { transport.get("https://www.googleapis.com/oauth2/v3/certs") }
      .to raise_error(Faraday::ConnectionFailed)
  end

  it "maps ECONNABORTED to Faraday::ConnectionFailed" do
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_raise(Errno::ECONNABORTED.new("aborted"))

    expect { transport.get("https://www.googleapis.com/oauth2/v3/certs") }
      .to raise_error(Faraday::ConnectionFailed)
  end

  it "maps SSL errors to Faraday::SSLError and ETIMEDOUT to Faraday::TimeoutError" do
    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_raise(OpenSSL::SSL::SSLError.new("tls"))
    expect { transport.get("https://www.googleapis.com/oauth2/v3/certs") }
      .to raise_error(Faraday::SSLError)

    stub_request(:get, "https://www.googleapis.com/oauth2/v3/certs").to_raise(Errno::ETIMEDOUT.new("timed out"))
    expect { transport.get("https://www.googleapis.com/oauth2/v3/certs") }
      .to raise_error(Faraday::TimeoutError)
  end

  it "never retries a POST on IOError either" do
    stub = stub_request(:post, "https://oauth2.googleapis.com/token").to_raise(IOError.new("closed stream"))

    expect { transport.post("https://oauth2.googleapis.com/token", "a=b") }
      .to raise_error(Faraday::ConnectionFailed)
    expect(stub).to have_been_requested.once
  end

  it "never retries a POST on transport failure" do
    stub = stub_request(:post, "https://oauth2.googleapis.com/token").to_timeout

    expect { transport.post("https://oauth2.googleapis.com/token", "a=b") }
      .to raise_error(Faraday::TimeoutError)
    expect(stub).to have_been_requested.once
  end
end
