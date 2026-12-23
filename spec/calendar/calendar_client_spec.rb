# frozen_string_literal: true

require "spec_helper"
require "net/http"
require_relative "../../lib/calendar/calendar_client"

RSpec.describe SchoolBell::Calendar::CalendarClient do
  subject(:client) { described_class.new(access_token: "ya29.token") }

  let(:calendar_id) { "shared-family@group.calendar.google.com" }
  let(:encoded_calendar) { "shared-family%40group.calendar.google.com" }
  let(:events_url) { "https://www.googleapis.com/calendar/v3/calendars/#{encoded_calendar}/events" }
  let(:event_payload) { { "summary" => "Pupil Free Day", "start" => { "date" => "2026-10-12" } } }

  describe "error mapping" do
    it "maps 409 on insert to an Error carrying status_code 409" do
      stub_request(:post, events_url).to_return(status: 409, body: "{}",
                                                headers: { "Content-Type" => "application/json" })

      expect { client.insert_event(calendar_id, event_payload) }
        .to raise_error(described_class::Error) { |error| expect(error.status_code).to eq(409) }
    end

    it "maps 404 and 410 to their numeric status codes" do
      [404, 410].each do |code|
        stub_request(:patch, "#{events_url}/evt-1").to_return(status: code, body: "{}")

        expect { client.patch_event(calendar_id, "evt-1", event_payload) }
          .to raise_error(described_class::Error) { |error| expect(error.status_code).to eq(code) }
      end
    end

    it "maps route-critical 401 and 400 to their numeric status codes" do
      [401, 400].each do |code|
        stub_request(:patch, "#{events_url}/evt-1").to_return(status: code, body: "{}")

        expect { client.patch_event(calendar_id, "evt-1", event_payload) }
          .to raise_error(described_class::Error) { |error| expect(error.status_code).to eq(code) }
      end
    end

    it "carries numeric status_code for 429 and 5xx responses" do
      [429, 503].each do |code|
        stub_request(:post, events_url).to_return(status: code, body: "{}")

        expect { client.insert_event(calendar_id, event_payload) }
          .to raise_error(described_class::Error) { |error| expect(error.status_code).to eq(code) }
      end
    end

    it "carries nil status_code for transport failures" do
      stub_request(:post, events_url).to_timeout

      expect { client.insert_event(calendar_id, event_payload) }
        .to raise_error(described_class::Error) { |error| expect(error.status_code).to be_nil }
    end

    it "does not retry an insert automatically" do
      stub = stub_request(:post, events_url).to_return(status: 503, body: "{}")

      expect { client.insert_event(calendar_id, event_payload) }.to raise_error(described_class::Error)
      expect(stub).to have_been_requested.once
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
        .to_return(status: 200, body: { "id" => "evt with space" }.to_json)

      result = client.patch_event(calendar_id, "evt with space", event_payload)

      expect(result["id"]).to eq("evt with space")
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
          open_timeout: described_class::OPEN_TIMEOUT,
          read_timeout: described_class::READ_TIMEOUT,
          max_retries: 0,
          keep_alive_timeout: 30
        )
        .and_return(http)

      client.insert_event(calendar_id, event_payload)
    end

    it "defines positive timeout constants" do
      expect(described_class::OPEN_TIMEOUT).to be_positive
      expect(described_class::READ_TIMEOUT).to be_positive
    end
  end

  describe "payload omission (builder + client contract)" do
    it "sends no id key when the payload omits it (reinsert after tombstone)" do
      stub_request(:post, events_url)
        .with { |request| !JSON.parse(request.body).key?("id") }
        .to_return(status: 200, body: { "id" => "server-id" }.to_json)

      expect(client.insert_event(calendar_id, event_payload)["id"]).to eq("server-id")
    end

    it "sends a nil field as null rather than dropping it (null clears the field on PATCH)" do
      patch = stub_request(:patch, "#{events_url}/evt-1")
              .with { |request| JSON.parse(request.body).fetch("location", :missing).nil? }
              .to_return(status: 200, body: { "id" => "evt-1" }.to_json)

      client.patch_event(calendar_id, "evt-1", event_payload.merge("location" => nil))
      expect(patch).to have_been_requested.once
    end

    it "sends reminders unchanged, including useDefault false" do
      reminders = { "useDefault" => false, "overrides" => [{ "method" => "popup", "minutes" => 0 }] }
      insert = stub_request(:post, events_url)
               .with { |request| JSON.parse(request.body)["reminders"] == reminders }
               .to_return(status: 200, body: { "id" => "e1" }.to_json)

      client.insert_event(calendar_id, event_payload.merge("reminders" => reminders))
      expect(insert).to have_been_requested.once
    end
  end
end
