# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/decision_enricher"

RSpec.describe SchoolBell::Calendar::DecisionEnricher do
  subject(:enricher) { described_class.new }

  describe "#extract_noul_score" do
    it "parses numeric strings and returns nil for non-numeric strings" do
      expect(enricher.extract_noul_score("score" => "0.82")).to eq(0.82)
      expect(enricher.extract_noul_score("score" => "n/a")).to be_nil
      expect(enricher.extract_noul_score(0.45)).to eq(0.45)
    end
  end

  describe "#extract_choice" do
    it "returns zero probability when probabilities is missing or not a Hash" do
      expect(enricher.extract_choice("choice" => "sport", "probabilities" => "bad")).to eq(["sport", 0.0])
      expect(enricher.extract_choice("not-a-hash")).to eq([nil, 0.0])
    end

    it "reads probability from probabilities hash when confidence is absent" do
      answer = { "choice" => "sport", "probabilities" => { "sport" => 0.77 } }
      expect(enricher.extract_choice(answer)).to eq(["sport", 0.77])
    end
  end

  describe "#extract_duplicate_choice" do
    it "returns [nil, 0.0] when probabilities contains only new_item" do
      expect(enricher.extract_duplicate_choice("probabilities" => { "new_item" => 0.95 })).to eq([nil, 0.0])
    end

    it "computes duplicate probability against the highest non-new_item candidate" do
      answer = { "probabilities" => { "new_item" => 0.2, "n1" => 0.3, "n2" => 0.5 } }
      expect(enricher.extract_duplicate_choice(answer)).to eq(["n2", 0.8])
    end
  end

  describe "#apply_routine_check" do
    it "ignores nil/NaN, flags scores at or above the likely-routine threshold" do
      item = { "title" => "Library" }
      expect(enricher.apply_routine_check(item, { "score" => 0.95 })).to include(
        "likely_routine" => true, "needs_review" => true
      )
      expect(enricher.apply_routine_check(item, nil)).to eq(item)
      expect(enricher.apply_routine_check(item, Float::NAN)).to eq(item)
      expect(enricher.apply_routine_check(item, { "score" => 0.2 })).to eq(item)
    end
  end

  describe "#apply_whole_school_check" do
    it "leaves item unchanged when score is between missing and whole-school thresholds" do
      item = { "title" => "Assembly", "year_groups" => [] }
      answer = { "score" => 0.5 }

      expect(enricher.send(:apply_whole_school_check, item, answer)).to eq(item)
    end

    it "marks needs_review when score is below MISSING_YEAR_GROUP_THRESHOLD" do
      item = { "title" => "Excursion", "year_groups" => [] }
      answer = { "score" => 0.1 }

      expect(enricher.send(:apply_whole_school_check, item, answer)["needs_review"]).to be(true)
    end
  end
end
