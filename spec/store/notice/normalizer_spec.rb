# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/store/notice/normalizer"

RSpec.describe SchoolBell::Store::Notice::Normalizer do
  it "normalizes raw notice hashes with defaults and metadata" do
    normalized = described_class.normalize(
      "fp-1",
      title: "Minimal",
      all_day: true,
      action_required: " Return note ",
      likely_routine: true,
      details_updated: true
    )

    expect(normalized).to include(
      fingerprint: "fp-1", title: "Minimal", start_date: nil, end_date: nil,
      all_day: true, year_groups: [], action_required: "Return note", status: "pending",
      sync_status: "unsynced", likely_routine: true, details_updated: true, mentions: []
    )
    expect(normalized[:possible_duplicate_of]).to be_nil
  end

  it "normalizes action_required values and detects presence" do
    expect(described_class.normalize_action_required(true)).to be(true)
    expect(described_class.normalize_action_required(false)).to be(false)
    expect(described_class.normalize_action_required("   ")).to be(false)
    expect(described_class.normalize_action_required(42)).to be(false)
    expect(described_class.action_required_present?("Yes")).to be(true)
    expect(described_class.action_required_present?(" ")).to be(false)
  end

  it "normalizes, deduplicates, and caps mentions" do
    mentions = described_class.normalize_mentions(
      [
        { quote: " Book Fair ", section_name: "Dates", newsletter_sha256: "sha-1" },
        { quote: "book fair", section_name: "Body" },
        "not-a-hash",
        { quote: "" },
        { quote: "Quote 2" }, { quote: "Quote 3" }, { quote: "Quote 4" }, { quote: "Quote 5" }, { quote: "Quote 6" }
      ],
      max_mentions: 5
    )

    expect(mentions.map { |m| m[:quote] }).to eq(["Book Fair", "Quote 2", "Quote 3", "Quote 4", "Quote 5"])
    expect(mentions.first[:section_name]).to eq("Dates")
    expect(mentions.first[:newsletter_sha256]).to eq("sha-1")
  end

  it "tidies and caps the mentions of a saved event" do
    quotes = [" Book Fair ", "book fair", "Book   fair in hall", "book fair in hall",
              "Quote 2", "Quote 3", "Quote 4", "Quote 5"]
    saved = described_class.normalize("fp-1", { mentions: ["not-a-hash", *quotes.map { |quote| { quote: quote } }] })

    expect(saved[:mentions].map { |m| m[:quote] })
      .to eq(["Book Fair", "Book   fair in hall", "Quote 2", "Quote 3", "Quote 4"])
  end
end
