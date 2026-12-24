# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/extraction/open_router_transport"

RSpec.describe SchoolBell::Extraction::OpenRouterTransport do
  let(:options) { [] }
  let(:connection) do
    Faraday.new(url: described_class::BASE_URL) do |f|
      f.adapter(:test) do |stub|
        stub.post("/slow") { sleep(2) }
        stub.post("/quick") do |env|
          options << env.request
          [200, {}, "{}"]
        end
      end
    end
  end
  let(:transport) { described_class.new(api_key: "k", connection: connection) }

  # Two timers that end together can both go off, and the second then stops whatever
  # code runs next.
  it "leaves no late timeout behind to stop the code after it" do
    40.times do
      expect { transport.post_json("/slow", {}, seconds: 0.005) }.to raise_error(described_class::TimeoutFailure)
      expect { sleep(0.001) }.not_to raise_error
    end
  end

  it "never gives the connection the same limit as the whole request" do
    [0.5, 9.0, 10.0, 10.5, 30].each { |seconds| transport.post_json("/quick", {}, seconds: seconds) }

    expect(options.map(&:open_timeout)).to eq([1.5, 10.0, 11.0, 11.5, 10])
    expect(options.map(&:timeout)).to eq([1.5, 10.0, 11.0, 11.5, 31])
  end
end
