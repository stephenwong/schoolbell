# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/duplicate_matcher"
require_relative "../../lib/calendar/notice_deduplicator"

RSpec.describe "Deduplication contract parity" do
  it "locks shared thresholds, window, and choice-option limits" do
    expect(SchoolBell::Calendar::DuplicateMatcher::AUTO_MERGE_THRESHOLD).to eq(0.75)
    expect(SchoolBell::Calendar::DuplicateMatcher::POSSIBLE_DUP_THRESHOLD).to eq(0.45)
    expect(SchoolBell::Calendar::DuplicateMatcher::DROP_RELEVANCE_THRESHOLD).to eq(0.35)
    expect(SchoolBell::Calendar::DuplicateMatcher::REVIEW_RELEVANCE_THRESHOLD).to eq(0.70)
    expect(SchoolBell::Calendar::NoticeDeduplicator::AUTO_MERGE_THRESHOLD).to eq(0.75)
    expect(SchoolBell::Calendar::NoticeDeduplicator::POSSIBLE_DUP_THRESHOLD).to eq(0.45)
    expect(SchoolBell::Calendar::DuplicateMatcher::CANDIDATE_WINDOW_DAYS).to eq(30)
    expect(SchoolBell::Calendar::NoticeDeduplicator::CANDIDATE_WINDOW_DAYS).to eq(30)
    expect(SchoolBell::Calendar::DuplicateMatcher::MAX_CHOICE_OPTIONS).to eq(250)
    expect(SchoolBell::Calendar::NoticeDeduplicator::MAX_CHOICE_OPTIONS).to eq(250)
  end

  it "locks the fallback and matcher threshold constants" do
    expect(SchoolBell::Calendar::DuplicateMatcherFallback::HIGH_OVERLAP).to eq(0.8)
    expect(SchoolBell::Calendar::DuplicateMatcherFallback::MED_OVERLAP).to eq(0.5)
  end
end
