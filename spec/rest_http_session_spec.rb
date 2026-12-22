# frozen_string_literal: true

require "spec_helper"
require "net/http"
require_relative "../lib/rest_http_session"

RSpec.describe SchoolBell::RestHttpSession do
  let(:options) do
    { key: "schoolbell_http_test_1", host: "firestore.googleapis.com", port: 443, use_ssl: true,
      open_timeout: 10, read_timeout: 30 }
  end

  before { described_class.clear_prefix!("schoolbell_http_") }
  after { described_class.clear_prefix!("schoolbell_http_") }

  def stub_start(http)
    allow(Net::HTTP).to receive(:start).and_return(http)
  end

  it "memoizes one session per key and passes explicit timeouts with internal retries disabled" do
    http = instance_double(Net::HTTP)
    expect(Net::HTTP).to receive(:start)
      .with("firestore.googleapis.com", 443, use_ssl: true, open_timeout: 10, read_timeout: 30,
                                             max_retries: 0, keep_alive_timeout: 30)
      .once.and_return(http)

    first = described_class.session_for(options)
    second = described_class.session_for(options)

    expect(first).to equal(http)
    expect(second).to equal(http)
  end

  it "gives a new thread its own session" do
    http = instance_double(Net::HTTP)
    expect(Net::HTTP).to receive(:start).twice.and_return(http)
    described_class.session_for(options)

    Thread.new { described_class.session_for(options) }.join

    expect(Thread.current[options[:key]]).to equal(http)
  end

  it "drop finishes and forgets the session so the next call starts a fresh one" do
    http = instance_double(Net::HTTP)
    allow(http).to receive(:started?).and_return(true)
    expect(http).to receive(:finish)
    stub_start(http)
    described_class.session_for(options)

    described_class.drop(options[:key])

    expect(Thread.current[options[:key]]).to be_nil
  end

  it "perform retries once on a stale-connection error when retry_on_stale is set, on a fresh session" do
    http = instance_double(Net::HTTP)
    allow(http).to receive(:started?).and_return(true)
    allow(http).to receive(:finish)
    expect(Net::HTTP).to receive(:start).twice.and_return(http)
    attempts = [0]

    result = described_class.perform(options, retry_on_stale: true, transport_errors: [EOFError]) do |_session|
      attempts[0] += 1
      raise EOFError, "closed" if attempts[0] == 1

      :ok
    end

    expect(result).to eq(:ok)
    expect(attempts[0]).to eq(2)
  end

  it "perform never retries when retry_on_stale is false, and still drops the session" do
    http = instance_double(Net::HTTP)
    allow(http).to receive(:started?).and_return(true)
    allow(http).to receive(:finish)
    stub_start(http)
    described_class.session_for(options)

    expect do
      described_class.perform(options, retry_on_stale: false, transport_errors: [EOFError]) do |_session|
        raise EOFError, "closed"
      end
    end.to raise_error(EOFError)

    expect(Thread.current[options[:key]]).to be_nil
  end

  it "perform gives up after one stale retry" do
    http = instance_double(Net::HTTP)
    allow(http).to receive(:started?).and_return(true)
    allow(http).to receive(:finish)
    stub_start(http)
    attempts = [0]

    expect do
      described_class.perform(options, retry_on_stale: true, transport_errors: [EOFError]) do |_session|
        attempts[0] += 1
        raise EOFError, "closed"
      end
    end.to raise_error(EOFError)

    expect(attempts[0]).to eq(2)
  end

  it "clear_prefix! forgets only matching sessions" do
    http = instance_double(Net::HTTP)
    allow(http).to receive(:started?).and_return(true)
    allow(http).to receive(:finish)
    stub_start(http)
    described_class.session_for(options.merge(key: "schoolbell_http_a"))
    described_class.session_for(options.merge(key: "other_b"))

    described_class.clear_prefix!("schoolbell_http_")

    expect(Thread.current["schoolbell_http_a"]).to be_nil
    expect(Thread.current["other_b"]).to equal(http)
  end
end
