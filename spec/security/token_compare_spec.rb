# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/token_compare"

RSpec.describe SchoolBell::Security::TokenCompare do
  it "returns false for blank comparisons and matches exact values" do
    expect(described_class.secure_match?("abc", "abc")).to be(true)
    expect(described_class.secure_match?("abc", "abd")).to be(false)
    expect(described_class.secure_match?("", "")).to be(false)
    expect(described_class.secure_match?(nil, "abc")).to be(false)
  end

  it "evaluates every candidate without early exit" do
    candidates = %w[first match last]
    expect(described_class).to receive(:secure_match?).exactly(3).times.and_call_original

    expect(described_class.secure_match_any?("match", candidates)).to be(true)
  end

  it "delegates empty handling to secure_match? and handles empty candidates" do
    expect(described_class.secure_match_any?("", ["a", ""])).to be(false)
    expect(described_class.secure_match_any?("abc", [])).to be(false)
  end
end
