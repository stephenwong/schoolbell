# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../support/firestore_rest_client_context"

RSpec.describe SchoolBell::Store::FirestoreRestClient do
  include_context "firestore rest client"

  describe "value codec (exact wire assertions)" do
    it "encodes nil as explicit nullValue, integers as strings, floats, booleans, timestamps, empty arrays and maps" do
      captured = nil
      stub_request(:patch, doc_url).with do |req|
        captured = JSON.parse(req.body)
        true
      end
                                   .to_return(status: 200, body: "{}")

      collection("notices").doc("fp1").set(
        {
          nothing: nil, flag: true, count: 42, confidence: 0.9, title: "Assembly",
          expires_at: Time.utc(2027, 1, 2, 3, 4, 5), empty_list: [], year_groups: ["Year 3"],
          children: [{ name: "Mia", year_group: "Year 3" }]
        }
      )

      expect(captured["fields"]).to eq(
        "nothing" => { "nullValue" => nil },
        "flag" => { "booleanValue" => true },
        "count" => { "integerValue" => "42" },
        "confidence" => { "doubleValue" => 0.9 },
        "title" => { "stringValue" => "Assembly" },
        "expires_at" => { "timestampValue" => "2027-01-02T03:04:05Z" },
        "empty_list" => { "arrayValue" => {} },
        "year_groups" => { "arrayValue" => { "values" => [{ "stringValue" => "Year 3" }] } },
        "children" => {
          "arrayValue" => {
            "values" => [{
              "mapValue" => {
                "fields" => {
                  "name" => { "stringValue" => "Mia" },
                  "year_group" => { "stringValue" => "Year 3" }
                }
              }
            }]
          }
        }
      )
    end

    it "decodes read-back types: Time, Float, Integer, empty array key-present, explicit null key-present" do
      body = {
        "name" => doc_name,
        "fields" => {
          "parse_at" => { "timestampValue" => "2026-10-12T01:02:03Z" },
          "confidence" => { "doubleValue" => 0.75 },
          "count" => { "integerValue" => "7" },
          "nothing" => { "nullValue" => nil },
          "empty_list" => { "arrayValue" => {} },
          "children" => {
            "arrayValue" => {
              "values" => [{ "mapValue" => { "fields" => { "name" => { "stringValue" => "Mia" } } } }]
            }
          }
        }
      }
      stub_request(:get, doc_url).to_return(status: 200, body: body.to_json)

      snap = collection("notices").doc("fp1").get

      expect(snap.exists?).to be(true)
      expect(snap.document_id).to eq("fp1")
      expect(snap.data[:parse_at]).to eq(Time.utc(2026, 10, 12, 1, 2, 3))
      expect(snap.data[:confidence]).to eq(0.75)
      expect(snap.data[:count]).to eq(7)
      expect(snap.data.key?(:nothing)).to be(true)
      expect(snap.data[:nothing]).to be_nil
      expect(snap.data[:empty_list]).to eq([])
      expect(snap.data[:children]).to eq([{ name: "Mia" }])
    end

    it "reads a missing document as a non-existent snapshot" do
      stub_request(:get, doc_url).to_return(status: 404, body: { "error" => { "status" => "NOT_FOUND" } }.to_json)

      snap = collection("notices").doc("fp1").get

      expect(snap.exists?).to be(false)
      expect(snap.data).to be_nil
    end

    it "encodes a nil expires_at as explicit timestamp-free null for calendar-linked docs" do
      captured = nil
      stub_request(:patch, doc_url).with do |req|
        captured = JSON.parse(req.body)
        true
      end
                                   .to_return(status: 200, body: "{}")

      collection("notices").doc("fp1").set({ expires_at: nil })

      expect(captured["fields"]["expires_at"]).to eq({ "nullValue" => nil })
    end
  end
end
