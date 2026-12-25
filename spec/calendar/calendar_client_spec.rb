# frozen_string_literal: true

require "spec_helper"
require "net/http"
require_relative "../../lib/calendar/calendar_client"

RSpec.describe SchoolBell::Calendar::CalendarClient do
  subject(:client) { described_class.new(access_token: "ya29.token") }

  let(:calendar_id) { "shared-family@group.calendar.google.com" }
  let(:encoded_calendar) { "shared-family%40group.calendar.google.com" }
  let(:events_url) { "https://www.googleapis.com/calendar/v3/calendars/#{encoded_calendar}/events" }
  # A nil field, and false and 0 inside reminders, must all reach Google as sent.
  let(:event_payload) do
    { "summary" => "Pupil Free Day", "start" => { "date" => "2026-10-12" }, "location" => nil,
      "reminders" => { "useDefault" => false, "overrides" => [{ "method" => "popup", "minutes" => 0 }] } }
  end

  describe "error mapping" do
    it "carries Google's status code, having sent the request once" do
      rows = { "insert" => [409, 429, 503], "patch" => [400, 401, 404, 410] }
             .flat_map { |call, codes| codes.map { |code| [call, code] } }
      results = rows.to_h do |call, code|
        sent = 0
        # Each row has its own address, because WebMock adds up requests to one.
        url = "https://www.googleapis.com/calendar/v3/calendars/cal-#{code}/events"
        url += "/evt-1" if call == "patch"
        stub_request(call == "patch" ? :patch : :post, url).to_return do |_request|
          sent += 1
          { status: code, body: "{}" }
        end

        begin
          args = call == "patch" ? ["cal-#{code}", "evt-1"] : ["cal-#{code}"]
          client.public_send("#{call}_event", *args, event_payload)
        rescue described_class::Error => e
          ["#{call} #{code}", [e.status_code, sent]]
        end
      end

      expect(results).to eq(rows.to_h { |call, code| ["#{call} #{code}", [code, 1]] })
    end

    it "never retries an insert on transport failure (ambiguous outcome)" do
      stub = stub_request(:post, events_url).to_timeout

      expect { client.insert_event(calendar_id, event_payload) }
        .to raise_error(described_class::Error) { |error| expect(error.status_code).to be_nil }
      expect(stub).to have_been_requested.once
    end

    it "retries a patch once on a stale-connection transport failure" do
      calls = [0]
      stub_request(:patch, "#{events_url}/evt-1").to_return do |_req|
        calls[0] += 1
        raise Timeout::Error if calls[0] == 1

        { status: 200, body: { "id" => "evt-1" }.to_json }
      end

      result = client.patch_event(calendar_id, "evt-1", event_payload)

      expect(result["id"]).to eq("evt-1")
      expect(calls[0]).to eq(2)
    end

    it "retries a list once on a stale-connection transport failure" do
      calls = [0]
      stub_request(:get, events_url).to_return do |_req|
        calls[0] += 1
        raise Timeout::Error if calls[0] == 1

        { status: 200, body: { "items" => [] }.to_json }
      end

      expect(client.list_events(calendar_id)["items"]).to eq([])
      expect(calls[0]).to eq(2)
    end
  end

  describe "requests" do
    it "sends the bearer token and JSON payload on insert and returns the parsed event" do
      stub_request(:post, events_url)
        .with(headers: { "Authorization" => "Bearer ya29.token", "Content-Type" => "application/json" },
              body: event_payload.to_json)
        .to_return(status: 200, body: { "id" => "evt-9", "htmlLink" => "https://x" }.to_json)

      result = client.insert_event(calendar_id, event_payload)

      expect(result).to eq({ "id" => "evt-9", "htmlLink" => "https://x" })
    end

    it "patch/encodes calendar and event IDs in the URL path" do
      stub_request(:patch, "#{events_url}/evt%20with%20space")
        .with(body: event_payload.to_json)
        .to_return(status: 200, body: { "id" => "evt with space" }.to_json)

      result = client.patch_event(calendar_id, "evt with space", event_payload)

      expect(result["id"]).to eq("evt with space")
    end

    it "deletes an event, which Google answers with an empty body" do
      stub_request(:delete, "#{events_url}/evt-1").to_return(status: 204, body: "")

      expect(client.delete_event(calendar_id, "evt-1")).to eq({})
    end

    it "lists events with camelCase query params and returns items plus nextPageToken" do
      stub_request(:get, events_url)
        .with(query: {
                "privateExtendedProperty" => "fingerprint=abc", "timeMin" => "2026-10-01T00:00:00Z",
                "timeMax" => "2026-10-31T00:00:00Z", "timeZone" => "Australia/Sydney",
                "maxResults" => "250", "pageToken" => "tok-1"
              })
        .to_return(status: 200, body: { "items" => [{ "id" => "e1" }], "nextPageToken" => "tok-2" }.to_json)

      result = client.list_events(
        calendar_id, private_extended_property: "fingerprint=abc", time_min: "2026-10-01T00:00:00Z",
                     time_max: "2026-10-31T00:00:00Z", time_zone: "Australia/Sydney", max_results: 250,
                     page_token: "tok-1"
      )

      expect(result["items"]).to eq([{ "id" => "e1" }])
      expect(result["nextPageToken"]).to eq("tok-2")
    end

    it "omits nil query params" do
      stub_request(:get, events_url)
        .with(query: { "maxResults" => "10" })
        .to_return(status: 200, body: { "items" => [] }.to_json)

      client.list_events(calendar_id, max_results: 10, page_token: nil)
    end

    it "raises ArgumentError for unknown list params" do
      expect { client.list_events(calendar_id, bogus: 1) }.to raise_error(ArgumentError, /bogus/)
    end
  end

  describe "timeouts" do
    it "passes explicit open/read timeouts to Net::HTTP with internal retries disabled and keep-alive set" do
      http = instance_double(Net::HTTP)
      response = instance_double(Net::HTTPResponse, code: "200", body: "{}")
      allow(http).to receive(:request).and_return(response)
      expect(Net::HTTP).to receive(:start)
        .with(
          "www.googleapis.com", 443,
          use_ssl: true,
          open_timeout: 10,
          read_timeout: 30,
          max_retries: 0,
          keep_alive_timeout: 30
        )
        .and_return(http)

      client.insert_event(calendar_id, event_payload)
    end
  end
end
