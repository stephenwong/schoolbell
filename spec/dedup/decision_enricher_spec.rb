# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/dedup/decision_enricher"

RSpec.describe SchoolBell::Dedup::DecisionEnricher do
  subject(:enricher) { described_class.new }

  # Unified malformed-value rows (#221): the three former subset lists
  # behaved identically through the single safe_probability funnel, so
  # one labelled table now drives all of them. Row names keep failures
  # localizable to the exact bad shape.
  bad_values = [
    { name: "true", value: true },
    { name: "a hash", value: { "x" => 1 } },
    { name: "an array", value: [0.5] },
    { name: "a non-numeric string", value: "n/a" },
    { name: "nil", value: nil },
    { name: "NaN", value: Float::NAN },
    { name: "infinity", value: Float::INFINITY }
  ]

  describe "#extract_noul_score" do
    it "parses numeric strings and returns nil for non-numeric strings" do
      expect(enricher.extract_noul_score("score" => "0.82")).to eq(0.82)
      expect(enricher.extract_noul_score("score" => "n/a")).to be_nil
      expect(enricher.extract_noul_score(0.45)).to eq(0.45)
    end
  end

  describe "#safe_probability" do
    it "accepts numerics and numeric strings" do
      expect(enricher.safe_probability("0.77")).to eq(0.77)
      expect(enricher.safe_probability(1)).to eq(1.0)
    end

    bad_values.each do |row|
      it "returns nil for #{row[:name]}" do
        expect(enricher.safe_probability(row[:value])).to be_nil
      end
    end

    it "clamps finite numeric results to 0.0..1.0" do
      expect(enricher.safe_probability(1.5)).to eq(1.0)
      expect(enricher.safe_probability(-0.25)).to eq(0.0)
      expect(enricher.safe_probability("1.2")).to eq(1.0)
      expect(enricher.safe_probability("-1")).to eq(0.0)
      expect(enricher.safe_probability(0.5)).to eq(0.5)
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

    it "keeps numeric-string probabilities working" do
      expect(enricher.extract_choice("choice" => "sport", "confidence" => "0.77")).to eq(["sport", 0.77])
      answer = { "choice" => "sport", "probabilities" => { "sport" => "0.77" } }
      expect(enricher.extract_choice(answer)).to eq(["sport", 0.77])
    end

    bad_values.each do |row|
      it "returns 0.0 without raising for a malformed confidence of #{row[:name]}" do
        expect(enricher.extract_choice("choice" => "sport", "confidence" => row[:value])).to eq(["sport", 0.0])
      end
    end

    it "returns 0.0 without raising for a malformed probability in the probabilities hash" do
      answer = { "choice" => "sport", "probabilities" => { "sport" => { "x" => 1 } } }
      expect(enricher.extract_choice(answer)).to eq(["sport", 0.0])
    end
  end

  describe "#extract_duplicate_choice" do
    it "returns [nil, 0.0] when probabilities contains only new_item" do
      expect(enricher.extract_duplicate_choice("probabilities" => { "new_item" => 0.95 })).to eq([nil, 0.0])
    end

    it "returns the argmax individual's probability, not 1 - P(new_item)" do
      answer = { "probabilities" => { "new_item" => 0.2, "n1" => 0.3, "n2" => 0.5 } }
      expect(enricher.extract_duplicate_choice(answer)).to eq(["n2", 0.5])
    end

    bad_values.each do |row|
      it "returns [nil, 0.0] for malformed new_item probability (#{row[:name]}) instead of an argmax" do
        answer = { "probabilities" => { "new_item" => row[:value], "n0" => 0.9 } }
        expect(enricher.extract_duplicate_choice(answer)).to eq([nil, 0.0])
      end
    end

    it "returns [nil, 0.0] when all candidate probabilities are malformed" do
      answer = { "probabilities" => { "new_item" => 0.1, "n0" => true, "n1" => { "x" => 1 } } }
      expect(enricher.extract_duplicate_choice(answer)).to eq([nil, 0.0])
    end

    it "ignores malformed candidates when another candidate is usable, including numeric strings" do
      answer = { "probabilities" => { "new_item" => "0.05", "n0" => [0.9], "n1" => "0.80" } }
      expect(enricher.extract_duplicate_choice(answer)).to eq(["n1", 0.8])
    end
  end

  describe "#extract_duplicate_aggregate_probability" do
    it "returns 1 - P(new_item) for the split-mass fixture and nil for malformed answers" do
      answer = { "probabilities" => { "n0" => 0.30, "n1" => 0.35, "n2" => 0.30, "new_item" => 0.05 } }
      expect(enricher.extract_duplicate_aggregate_probability(answer)).to be_within(0.001).of(0.95)
      expect(enricher.extract_duplicate_aggregate_probability("choice" => "n0", "confidence" => 0.9)).to be_nil
      bad = { "probabilities" => { "new_item" => true, "n0" => 0.9 } }
      expect(enricher.extract_duplicate_aggregate_probability(bad)).to be_nil
      all_bad = { "probabilities" => { "new_item" => 0.1, "n0" => {} } }
      expect(enricher.extract_duplicate_aggregate_probability(all_bad)).to be_nil
    end
  end

  # Literal numbers, so that a changed limit fails here.
  describe "the score limits of each extra question" do
    def apply(item, suffix, answer) = enricher.apply_event(item, "e0", { "e0_#{suffix}" => answer })

    it "drops a soft action only below 0.50" do
      item = { "action_required" => "Cheer" }

      outcomes = [0.49, 0.50].to_h { |score| [score, apply(item, "act", score)["action_required"]] }

      expect(outcomes).to eq(0.49 => nil, 0.50 => "Cheer")
    end

    it "fills in Whole School from 0.75, and asks for a review below 0.35" do
      outcomes = [0.75, 0.74, 0.35, 0.34].to_h do |score|
        [score, apply({ "year_groups" => [] }, "all", score).values_at("year_groups", "needs_review")]
      end

      expect(outcomes).to eq(0.75 => [["Whole School"], nil], 0.74 => [[], nil], 0.35 => [[], nil], 0.34 => [[], true])
    end

    it "takes a category only from 0.65" do
      outcomes = [0.65, 0.64].to_h do |sure|
        [sure, apply({}, "cat", { "choice" => "sport", "confidence" => sure })["category"]]
      end

      expect(outcomes).to eq(0.65 => "sport", 0.64 => nil)
    end

    it "marks a likely routine from 0.80" do
      answers = { "0.80" => { "score" => 0.80 }, "0.79" => { "score" => 0.79 }, "none" => nil, "NaN" => Float::NAN }

      outcomes = answers.transform_values { |answer| enricher.apply_routine_check({}, answer) }

      flagged = { "likely_routine" => true, "needs_review" => true }
      expect(outcomes).to eq("0.80" => flagged, "0.79" => {}, "none" => {}, "NaN" => {})
    end
  end

  describe "#usable_duplicate_answer?" do
    it "accepts choice/confidence and probabilities-only shapes for allowed ids" do
      expect(enricher.usable_duplicate_answer?({ "choice" => "n0", "confidence" => "0.9" }, %w[n0 x0])).to be(true)
      probs = { "probabilities" => { "n0" => 0.85, "new_item" => 0.15 } }
      expect(enricher.usable_duplicate_answer?(probs, %w[n0])).to be(true)
      only_new = { "probabilities" => { "new_item" => 0.95 } }
      expect(enricher.usable_duplicate_answer?(only_new, %w[n0])).to be(true)
    end

    it "requires P(new_item) > 0.5 when the probabilities hash has no candidate keys" do
      expect(enricher.usable_duplicate_answer?({ "probabilities" => { "new_item" => 0.95 } }, %w[n0])).to be(true)
      expect(enricher.usable_duplicate_answer?({ "probabilities" => { "new_item" => "0.95" } }, %w[n0])).to be(true)
      expect(enricher.usable_duplicate_answer?({ "probabilities" => { "new_item" => 0.05 } }, %w[n0])).to be(false)
      expect(enricher.usable_duplicate_answer?({ "probabilities" => { "new_item" => 0.5 } }, %w[n0])).to be(false)
    end

    it "reads the choice probability from a probabilities hash and rejects choices with no probability source" do
      by_probs = { "choice" => "n0", "probabilities" => { "n0" => 0.85 } }
      expect(enricher.usable_duplicate_answer?(by_probs, %w[n0])).to be(true)
      expect(enricher.usable_duplicate_answer?({ "choice" => "n0" }, %w[n0])).to be(false)
      expect(enricher.usable_duplicate_answer?({ "choice" => "n0", "probabilities" => "bad" }, %w[n0])).to be(false)
    end

    it "rejects probabilities answers naming candidate ids outside the shortlist" do
      probs = { "probabilities" => { "bogus" => 0.5, "new_item" => 0.2 } }
      expect(enricher.usable_duplicate_answer?(probs, %w[n0])).to be(false)
    end

    it "rejects missing, malformed, and unknown-id duplicate answers" do
      expect(enricher.usable_duplicate_answer?(nil, %w[n0])).to be(false)
      expect(enricher.usable_duplicate_answer?({}, %w[n0])).to be(false)
      expect(enricher.usable_duplicate_answer?({ "choice" => "bogus", "confidence" => 0.9 }, %w[n0])).to be(false)
      expect(enricher.usable_duplicate_answer?({ "choice" => "n0", "confidence" => true }, %w[n0])).to be(false)
      bad_new = { "probabilities" => { "new_item" => {}, "n0" => 0.9 } }
      expect(enricher.usable_duplicate_answer?(bad_new, %w[n0])).to be(false)
      bad_cands = { "probabilities" => { "new_item" => 0.1, "n0" => [] } }
      expect(enricher.usable_duplicate_answer?(bad_cands, %w[n0])).to be(false)
    end
  end
end
