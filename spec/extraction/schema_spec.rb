# frozen_string_literal: true

require "json"
require "spec_helper"
require_relative "../../lib/extraction/sanitizer"
require_relative "../../lib/extraction/schema"

RSpec.describe SchoolBell::Extraction::Schema do
  describe "RESPONSE_SCHEMA" do
    subject(:schema) { described_class::RESPONSE_SCHEMA }

    it "is frozen and JSON-serializable" do
      expect(schema).to be_frozen
      expect { JSON.generate(schema) }.not_to raise_error
    end

    it "requires every field and allows no others, as strict answers need" do
      [schema, schema.dig("properties", "events", "items"), schema.dig("properties", "routines", "items")]
        .each do |object|
          expect(object["type"]).to eq("object")
          expect(object["required"]).to eq(object["properties"].keys)
          expect(object["additionalProperties"]).to be(false)
        end
    end

    def fields_by_type(properties)
      properties.group_by { |_name, field| field["type"] }.transform_values { |pairs| pairs.map(&:first).sort }
    end

    it "gives each field its type, and says which may be blank" do
      events = schema.dig("properties", "events", "items", "properties")
      routines = schema.dig("properties", "routines", "items", "properties")
      nullable = %w[string null]

      expect(fields_by_type(schema["properties"]))
        .to eq("string" => %w[newsletter_title], nullable => %w[newsletter_date], "array" => %w[events routines])
      expect(fields_by_type(events)).to eq(
        "string" => %w[source_quote start_date title], "boolean" => %w[all_day], "number" => %w[confidence],
        nullable => %w[action_required deadline end_date end_time location prep_idea prep_notes section_name
                       start_time],
        "array" => %w[year_groups]
      )
      expect(fields_by_type(routines)).to eq(
        "string" => %w[source_quote title], "number" => %w[confidence], "array" => %w[days_of_week year_groups],
        nullable => %w[effective_label end_date section_name start_date]
      )
      lists = [events["year_groups"], routines["year_groups"], routines["days_of_week"]]
      expect(lists.map { |field| field["items"] }).to all(eq("type" => "string"))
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
