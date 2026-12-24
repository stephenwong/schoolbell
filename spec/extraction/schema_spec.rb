# frozen_string_literal: true

require "json"
require "spec_helper"
require_relative "../../lib/extraction/sanitizer"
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

    let(:expected_routine_fields) do
      %w[
        title year_groups days_of_week effective_label
        start_date end_date source_quote section_name confidence
      ]
    end

    it "is frozen and JSON-serializable" do
      expect(schema).to be_frozen
      expect { JSON.generate(schema) }.not_to raise_error
    end

    it "defines top-level OBJECT with newsletter_title, events, and optional routines and newsletter_date" do
      expect(schema["type"]).to eq("OBJECT")
      expect(schema["required"]).to contain_exactly("newsletter_title", "events")
      expect(schema["properties"].keys).to contain_exactly("newsletter_title", "newsletter_date", "events", "routines")
      expect(schema["properties"]["newsletter_date"]).to eq("type" => "STRING", "nullable" => true)
      expect(schema["properties"]["newsletter_title"]["type"]).to eq("STRING")
      expect(schema["properties"]["events"]["type"]).to eq("ARRAY")
      expect(schema["properties"]["routines"]["type"]).to eq("ARRAY")
    end

    it "defines all 13 event properties" do
      item = schema.dig("properties", "events", "items")
      expect(item["type"]).to eq("OBJECT")
      expect(item["properties"].keys).to match_array(expected_event_fields)
    end

    {
      "all_day" => "BOOLEAN",
      "confidence" => "NUMBER",
      "section_name" => "STRING"
    }.each do |field, type|
      it "defines event property #{field} as #{type}" do
        props = schema.dig("properties", "events", "items", "properties")

        expect(props[field]["type"]).to eq(type)
      end
    end

    it "marks event section_name as nullable" do
      props = schema.dig("properties", "events", "items", "properties")

      expect(props["section_name"]["nullable"]).to be(true)
    end

    it "defines event year_groups as an ARRAY of STRING" do
      props = schema.dig("properties", "events", "items", "properties")

      expect(props["year_groups"]).to include("type" => "ARRAY", "items" => { "type" => "STRING" })
    end

    it "marks required core fields on each event" do
      required = schema.dig("properties", "events", "items", "required")
      expect(required).to include("title", "start_date", "all_day", "confidence", "source_quote")
      expect(required).not_to include("page_number")
    end

    it "defines all routine properties with expected required fields" do
      item = schema.dig("properties", "routines", "items")
      expect(item["type"]).to eq("OBJECT")
      expect(item["properties"].keys).to match_array(expected_routine_fields)

      required = item["required"]
      expect(required).to contain_exactly("title", "year_groups", "days_of_week", "source_quote", "confidence")
    end

    {
      "title" => "STRING",
      "source_quote" => "STRING",
      "confidence" => "NUMBER"
    }.each do |field, type|
      it "defines routine property #{field} as #{type}" do
        props = schema.dig("properties", "routines", "items", "properties")

        expect(props[field]["type"]).to eq(type)
      end
    end

    %w[effective_label start_date end_date section_name].each do |field|
      it "defines routine #{field} as a nullable STRING" do
        props = schema.dig("properties", "routines", "items", "properties")

        expect(props[field]).to include("type" => "STRING", "nullable" => true)
      end
    end

    %w[year_groups days_of_week].each do |field|
      it "defines routine #{field} as an ARRAY of STRING" do
        props = schema.dig("properties", "routines", "items", "properties")

        expect(props[field]).to include("type" => "ARRAY", "items" => { "type" => "STRING" })
      end
    end

    it "keeps sanitized event and routine keys in parity with schema properties plus needs_review" do
      sanitizer = SchoolBell::Extraction::Sanitizer.new
      result = sanitizer.sanitize(
        {
          "newsletter_title" => "Term 1 2026",
          "events" => [{ "title" => "Assembly", "start_date" => "2026-05-01" }],
          "routines" => [{ "title" => "Library", "days_of_week" => ["WE"] }]
        }
      )

      event = result["events"].first
      routine = result["routines"].first
      expect(event.keys - ["needs_review"]).to match_array(described_class::EVENT_PROPERTIES.keys)
      expect(event).to have_key("needs_review")
      expect(routine.keys - ["needs_review"]).to match_array(described_class::ROUTINE_PROPERTIES.keys)
      expect(routine).to have_key("needs_review")
    end
  end
end
