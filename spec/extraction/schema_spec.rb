# frozen_string_literal: true

require "json"
require "spec_helper"
require_relative "../../lib/extraction/schema"

RSpec.describe SchoolBell::Extraction::Schema do
  describe "RESPONSE_SCHEMA" do
    subject(:schema) { described_class::RESPONSE_SCHEMA }

    let(:expected_event_fields) do
      %w[
        title start_date end_date start_time end_time all_day
        year_groups location action_required deadline confidence
        source_quote section_name
      ]
    end

    it "is frozen and JSON-serializable" do
      expect(schema).to be_frozen
      expect { JSON.generate(schema) }.not_to raise_error
    end

    it "defines top-level OBJECT with newsletter_title and events" do
      expect(schema["type"]).to eq("OBJECT")
      expect(schema["required"]).to contain_exactly("newsletter_title", "events")
      expect(schema["properties"].keys).to contain_exactly("newsletter_title", "events")
      expect(schema["properties"]["newsletter_title"]["type"]).to eq("STRING")
      expect(schema["properties"]["events"]["type"]).to eq("ARRAY")
    end

    it "defines all 13 event properties with expected types" do
      item = schema.dig("properties", "events", "items")
      expect(item["type"]).to eq("OBJECT")
      props = item["properties"]
      expect(props.keys).to match_array(expected_event_fields)

      expect(props["all_day"]["type"]).to eq("BOOLEAN")
      expect(props["confidence"]["type"]).to eq("NUMBER")
      expect(props["section_name"]["type"]).to eq("STRING")
      expect(props["section_name"]["nullable"]).to be(true)
      expect(props["year_groups"]).to include("type" => "ARRAY", "items" => { "type" => "STRING" })
    end

    it "marks required core fields on each event" do
      required = schema.dig("properties", "events", "items", "required")
      expect(required).to include("title", "start_date", "all_day", "confidence", "source_quote")
      expect(required).not_to include("page_number")
    end
  end
end
