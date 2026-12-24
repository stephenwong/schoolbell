# frozen_string_literal: true

require "base64"
require "json"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/open_router_client"

RSpec.describe SchoolBell::Extraction::OpenRouterClient do
  let(:api_key) { "test-secret-api-key" }
  let(:endpoint) { "https://openrouter.ai/api/v1/chat/completions" }
  let(:quota_breaker) { instance_double(SchoolBell::Ingestion::QuotaBreaker, consume!: 1) }
  let(:now) { [100.0] }
  let(:slept) { [] }
  let(:logged) { [] }
  let(:logger) do
    double("logger").tap { |log| allow(log).to receive(:info) { |**fields| logged << fields } }
  end
  let(:settings) { {} }
  let(:client) do
    described_class.new(api_key: api_key, model: "meta/muse-ember-1.1", quota_breaker: quota_breaker,
                        logger: logger, clock: -> { now.first }, sleeper: ->(seconds) { slept << seconds }, **settings)
  end
  let(:extracted) { { "newsletter_title" => "Term 4 Week 3", "events" => [], "routines" => [] } }

  def answer(content: JSON.generate(extracted), finish: "stop", **extra)
    { provider: "Google", model: "meta/muse-ember-1.1-20261101",
      choices: [{ finish_reason: finish, message: { content: content } }],
      usage: { prompt_tokens: 900, completion_tokens: 400, cost: 0.0031 } }.merge(extra).to_json
  end

  def reply(status: 200, body: answer, headers: {})
    { status: status, body: body, headers: { "Content-Type" => "application/json" }.merge(headers) }
  end

  def failure(code, message = "no", **metadata)
    { error: { code: code, message: message, metadata: metadata } }.to_json
  end

  def sent_bodies(stub_replies)
    bodies = []
    stub_request(:post, endpoint).to_return do |request|
      bodies << JSON.parse(request.body)
      stub_replies.shift
    end
    bodies
  end

  def extract(**) = client.extract("Swimming Carnival on 10 Nov", **)

  it "sends the text, images and answer format, only to hosts that don't train on them" do
    allow(Date).to receive(:today).and_return(Date.new(2026, 11, 2))
    bodies = sent_bodies([reply])

    expect(extract(images: [{ mime_type: "image/webp", data: "img" }], issue_date: "2026-11-01")).to eq(extracted)

    body = bodies.first
    expect(body).to include("model" => "meta/muse-ember-1.1", "reasoning" => { "effort" => "high" },
                            "provider" => { "data_collection" => "deny", "require_parameters" => true })
    expect(body["max_tokens"]).to be > 20_000
    system, user = body["messages"]
    expect(system).to eq("role" => "system", "content" => SchoolBell::Extraction::Prompt::EXTRACTION)
    expect(user["content"].first["text"]).to match(
      /\ACurrent date: 2026-11-02\nNewsletter date: 2026-11-01\n\n--- BEGIN.*\((\h{16})\) ---\nSwimming.*\(\1\) ---\z/m
    )
    image = "data:image/webp;base64,#{Base64.strict_encode64("img")}"
    expect(user["content"].last).to eq("type" => "image_url", "image_url" => { "url" => image })
    expect(a_request(:post, endpoint).with(headers: { "Authorization" => "Bearer #{api_key}" })).to have_been_made.once
  end

  it "asks for the app's answer format in the strict form, with every field listed" do
    bodies = sent_bodies([reply])
    extract
    format = bodies.first["response_format"]
    schema = format.dig("json_schema", "schema")
    event = schema.dig("properties", "events", "items")

    expect(format).to include("type" => "json_schema")
    expect(format["json_schema"]).to include("strict" => true)
    [schema, event, schema.dig("properties", "routines", "items")].each do |object|
      expect(object["required"]).to eq(object["properties"].keys)
      expect(object["additionalProperties"]).to be(false)
    end
    expect(event.dig("properties", "title")).to eq("type" => "string")
    expect(event.dig("properties", "end_date")).to eq("type" => %w[string null])
    expect(event.dig("properties", "year_groups")).to eq("type" => "array", "items" => { "type" => "string" })
    expect(event["properties"].keys).to eq(SchoolBell::Extraction::Schema::EVENT_PROPERTIES.keys)
  end

  describe "a model's own settings" do
    let(:settings) { { effort: "low", temperature: nil } }

    it "leaves out a setting the model refuses" do
      bodies = sent_bodies([reply])
      extract
      expect(bodies.first).to include("reasoning" => { "effort" => "low" })
      expect(bodies.first).not_to have_key("temperature")
    end
  end

  it "logs the host, model, time and cost, but none of the newsletter" do
    stub_request(:post, endpoint).to_return(reply)
    extract

    expect(logged).to contain_exactly(
      include(event: "ai_call", outcome: "ok", host: "Google", model: "meta/muse-ember-1.1-20261101", seconds: 0.0,
              cost_usd: 0.0031, prompt_tokens: 900, completion_tokens: 400)
    )
    expect(logged.to_s).not_to include("Swimming")
    expect(logged.to_s).not_to include(api_key)
  end

  describe "trying again" do
    it "tries another host once when the first is busy or broken, counting both tries" do
      bodies = sent_bodies([reply(status: 502, body: failure(502, provider_name: "Google")), reply])

      expect(extract(deadline: 140.0)).to eq(extracted)
      expect(bodies.map { |body| body["provider"]["ignore"] }).to eq([nil, ["Google"]])
      expect(quota_breaker).to have_received(:consume!).twice
      expect(logged.map { |fields| fields[:outcome] }).to eq(["HTTP 502", "ok"])
    end

    it "treats an error sent with a 200 status as a failure" do
      [failure(503), answer(finish: "error", provider: "Meta")].each do |body|
        stub_request(:post, endpoint).to_return(reply(body: body), reply)
        expect(extract).to eq(extracted)
      end
      stub_request(:post, endpoint).to_return(reply(body: failure(400)))
      expect { extract }.to raise_error(SchoolBell::Extraction::ExtractionError, "OpenRouter client error (HTTP 400)")
    end

    it "gives up after the second failure" do
      stub_request(:post, endpoint).to_return(reply(status: 500, body: "broken"))

      expect { extract }.to raise_error(SchoolBell::Extraction::ExtractionError, "OpenRouter error (HTTP 500)")
      expect(a_request(:post, endpoint)).to have_been_made.twice
    end

    it "only tries again when 15 seconds are left" do
      { 25.0 => 2, 25.1 => 1 }.each do |failed_after, tries|
        WebMock.reset_executed_requests!
        now[0] = 100.0
        stub_request(:post, endpoint).to_return do
          now[0] = 100.0 + failed_after
          reply(status: 503, body: failure(503))
        end

        expect { extract(deadline: 140.0) }.to raise_error(SchoolBell::Extraction::ExtractionError)
        expect(a_request(:post, endpoint)).to have_been_made.times(tries)
      end
    end

    it "waits as long as a busy host asks, unless that leaves too little time" do
      stub_request(:post, endpoint).to_return(reply(status: 429, body: failure(429), headers: { "Retry-After" => "3" }),
                                              reply)
      extract(deadline: 140.0)
      expect(slept).to eq([3.0])

      busy = reply(status: 429, body: failure(429), headers: { "Retry-After" => "26" })
      stub_request(:post, endpoint).to_return(busy)
      expect { extract(deadline: 140.0) }.to raise_error(SchoolBell::Extraction::ExtractionError, /HTTP 429/)
      expect(slept).to eq([3.0])
    end

    it "never tries again when the key, credit or request is refused" do
      [400, 401, 402, 403, 404].each do |status|
        WebMock.reset_executed_requests!
        stub_request(:post, endpoint).to_return(reply(status: status, body: failure(status, api_key)))

        expect { extract }.to raise_error(SchoolBell::Extraction::ExtractionError) { |error|
          expect(error.message).to eq("OpenRouter client error (HTTP #{status})")
        }
        expect(a_request(:post, endpoint)).to have_been_made.once
      end
    end

    it "never tries again when the answer was cut off or blocked" do
      { "length" => /cut off/, "content_filter" => /blocked/ }.each do |finish, message|
        WebMock.reset_executed_requests!
        stub_request(:post, endpoint).to_return(reply(body: answer(finish: finish)))

        expect { extract }.to raise_error(SchoolBell::Extraction::ExtractionError, message)
        expect(a_request(:post, endpoint)).to have_been_made.once
      end
    end
  end

  describe "time limits" do
    let(:slow) do
      Faraday.new(url: described_class::BASE_URL) do |f|
        f.adapter(:test) { |stub| stub.post("/api/v1/chat/completions") { sleep(2) } }
      end
    end
    let(:settings) { { connection: slow, try_seconds: 0.05 } }

    it "stops a try at its limit, even with no deadline" do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { extract }.to raise_error(SchoolBell::Extraction::ExtractionError, "OpenRouter request timed out")
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
      expect(logged.map { |fields| fields[:outcome] }).to eq(%w[timeout timeout])
    end

    it "gives each try 30 seconds, or the time left when that is less" do
      transport = instance_double(SchoolBell::Extraction::OpenRouterTransport)
      allow(SchoolBell::Extraction::OpenRouterTransport).to receive(:new).and_return(transport)
      limits = []
      allow(transport).to receive(:post_json) do |_path, _payload, seconds:|
        limits << seconds
        instance_double(Faraday::Response, status: 200, body: answer, headers: {})
      end
      reader = described_class.new(api_key: api_key, model: "m", quota_breaker: quota_breaker, clock: -> { 100.0 })

      [nil, 140.0, 118.0].each { |deadline| reader.extract("text", deadline: deadline) }
      expect(limits).to eq([30, 30, 18.0])
    end

    it "sends nothing when counting the call used up the time" do
      now = 0.0
      allow(quota_breaker).to receive(:consume!) { now = 20.0 }
      reader = described_class.new(api_key: api_key, model: "m", quota_breaker: quota_breaker, clock: -> { now })

      expect { reader.extract("text", deadline: 10.0) }
        .to raise_error(SchoolBell::Extraction::ExtractionError, /timed out/)
      expect(a_request(:post, endpoint)).not_to have_been_made
    end

    it "sends nothing once the deadline has passed" do
      expect { extract(deadline: 100.0) }.to raise_error(SchoolBell::Extraction::ExtractionError, /timed out/)
      expect(quota_breaker).not_to have_received(:consume!)
    end
  end

  it "turns anything unreadable into an extraction error" do
    [answer(content: "not json"), answer(content: "[]"), answer(content: ""), answer(content: nil), "[]", "{}", "nope",
     { choices: [] }.to_json].each do |body|
      stub_request(:post, endpoint).to_return(reply(body: body))
      expect { extract }.to raise_error(SchoolBell::Extraction::ExtractionError, /Invalid/), body
    end
  end

  it "names only the kind of connection error" do
    stub_request(:post, endpoint).to_raise(Faraday::ConnectionFailed.new("secret host"))
    expect { extract }.to raise_error(SchoolBell::Extraction::ExtractionError,
                                      "OpenRouter transport error: Faraday::ConnectionFailed")
  end

  it "stops when the daily limit is used up" do
    allow(quota_breaker).to receive(:consume!).and_raise(SchoolBell::QuotaErrors::QuotaExceededError)
    expect { extract }.to raise_error(SchoolBell::QuotaErrors::QuotaExceededError)
  end
end
