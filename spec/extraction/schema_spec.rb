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

    it "defines top-level OBJECT with newsletter_title, events, routines and newsletter_date" do
      expect(schema["type"]).to eq("object")
      expect(schema["required"]).to eq(schema["properties"].keys)
      expect(schema["properties"].keys).to contain_exactly("newsletter_title", "newsletter_date", "events", "routines")
      expect(schema["properties"]["newsletter_date"]).to eq("type" => %w[string null])
      expect(schema["properties"]["newsletter_title"]["type"]).to eq("string")
      expect(schema["properties"]["events"]["type"]).to eq("array")
      expect(schema["properties"]["routines"]["type"]).to eq("array")
    end

    it "defines all 13 event properties" do
      item = schema.dig("properties", "events", "items")
      expect(item["type"]).to eq("object")
      expect(item["properties"].keys).to match_array(expected_event_fields)
    end

    {
      "all_day" => "boolean",
      "confidence" => "number",
      "section_name" => %w[string null]
    }.each do |field, type|
      it "defines event property #{field} as #{type}" do
        props = schema.dig("properties", "events", "items", "properties")

        expect(props[field]["type"]).to eq(type)
      end
    end

    it "marks event section_name as nullable" do
      props = schema.dig("properties", "events", "items", "properties")

      expect(props["section_name"]["type"]).to eq(%w[string null])
    end

    it "defines event year_groups as an array of strings" do
      props = schema.dig("properties", "events", "items", "properties")

      expect(props["year_groups"]).to include("type" => "array", "items" => { "type" => "string" })
    end

    it "requires every field and allows no others, as strict answers need" do
      [schema, schema.dig("properties", "events", "items"), schema.dig("properties", "routines", "items")]
        .each do |object|
          expect(object["required"]).to eq(object["properties"].keys)
          expect(object["additionalProperties"]).to be(false)
        end
    end

    it "defines all routine properties" do
      item = schema.dig("properties", "routines", "items")
      expect(item["type"]).to eq("object")
      expect(item["properties"].keys).to match_array(expected_routine_fields)
    end

    {
      "title" => "string",
      "source_quote" => "string",
      "confidence" => "number"
    }.each do |field, type|
      it "defines routine property #{field} as #{type}" do
        props = schema.dig("properties", "routines", "items", "properties")

        expect(props[field]["type"]).to eq(type)
      end
    end

    %w[effective_label start_date end_date section_name].each do |field|
      it "defines routine #{field} as a nullable STRING" do
        props = schema.dig("properties", "routines", "items", "properties")

        expect(props[field]).to eq("type" => %w[string null])
      end
    end

    %w[year_groups days_of_week].each do |field|
      it "defines routine #{field} as an array of strings" do
        props = schema.dig("properties", "routines", "items", "properties")

        expect(props[field]).to include("type" => "array", "items" => { "type" => "string" })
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
