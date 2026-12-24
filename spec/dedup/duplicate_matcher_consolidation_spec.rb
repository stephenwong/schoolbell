# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/open_router_decisions_client"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../../lib/security/log_redactor"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/decide_capture_helper"

RSpec.describe SchoolBell::Dedup::DuplicateMatcher do
  include DecideCaptureHelper

  include_context "duplicate matcher fixtures"

  min_quote_tokens = SchoolBell::Dedup::DuplicateMatcherFallback::MIN_QUOTE_TOKENS
  describe "intra-batch consolidation" do
    it "collapses duplicate events within the same newsletter before matching against Firestore" do
      table_ev = {
        "title" => "End of Year Mass – Whole School",
        "start_date" => "2026-12-10",
        "start_time" => nil,
        "all_day" => true,
        "location" => nil,
        "source_quote" => "End of Year Mass - 10 Dec",
        "section_name" => "Important Dates",
        "year_groups" => ["Year 3"]
      }
      body_ev = {
        "title" => "End of Year Mass: Whole School",
        "start_date" => "2026-12-10",
        "start_time" => "09:30",
        "end_time" => "10:30",
        "location" => "School Hall",
        "source_quote" => "Join us for the End of Year Mass on Thursday 10 December at 9:30am in the School Hall.",
        "section_name" => "Principal's Message",
        "year_groups" => ["Whole School"]
      }

      stub_decide(decisions_client, "e0_rel" => score_answer(0.95))

      result = run_matcher(matcher,
                           events: [table_ev, body_ev],
                           routines: [],
                           existing_notices: [],
                           existing_routines: [])

      expect(result[:events].size).to eq(1)
      merged = result[:events].first[:event]
      expect(merged["start_time"]).to eq("09:30")
      expect(merged["end_time"]).to eq("10:30")
      expect(merged["all_day"]).to be(false)
      expect(merged["location"]).to eq("School Hall")
      expect(merged["year_groups"]).to contain_exactly("Year 3", "Whole School")
      expect(merged["source_quote"]).to include("Thursday 10 December")
      expect(merged["mentions"].size).to eq(2)
    end
  end

  it "keeps an event for every child when one of its mentions names no years" do
    stub_decide(decisions_client, "e0_rel" => score_answer(0.95))
    carnival = { "title" => "Swimming Carnival", "start_date" => "2026-12-10" }

    result = run_matcher(matcher, events: [carnival.merge("year_groups" => ["Year 3"]), carnival],
                                  routines: [], existing_notices: [], existing_routines: [])

    expect(result[:events].map { |entry| entry[:event]["year_groups"] }).to eq([[]])
  end

  describe "intra-batch token-overlap consolidation" do
    it "collapses same-date events whose reordered titles share every token" do
      first = { "title" => "Band Concert Semester 2", "start_date" => "2026-11-10" }
      second = { "title" => "Semester 2 Band Concert", "start_date" => "2026-11-10",
                 "location" => "School Hall", "start_time" => "19:00" }

      result = run_matcher(fallback_matcher,
                           events: [first, second], routines: [], existing_notices: [], existing_routines: [])

      expect(result[:events].size).to eq(1)
      merged = result[:events].first[:event]
      expect(merged["title"]).to eq("Band Concert Semester 2")
      expect(merged["location"]).to eq("School Hall")
      expect(merged["start_time"]).to eq("19:00")
    end
  end

  describe "intra-batch conflict guards (#10)" do
    # Parameterized conflict fixture (#210): only the conflicting fields vary.
    def notice_with(overrides = {})
      { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "start_time" => "09:00",
        "year_groups" => ["Year 3"] }.merge(overrides)
    end

    it "keeps token-similar distinct sessions with conflicting time and disjoint years as two events" do
      junior = notice_with
      senior = notice_with("title" => "Swimming Carnivals", "start_time" => "11:00",
                           "year_groups" => ["Year 5"])

      result = run_matcher(fallback_matcher, events: [junior, senior], routines: [], existing_notices: [],
                                             existing_routines: [])

      expect(result[:events].size).to eq(2)
      expect(result[:events].map { |e| e[:event]["start_time"] }).to eq(%w[09:00 11:00])
      expect(result[:events].map { |e| e[:event]["year_groups"] }).to eq([["Year 3"], ["Year 5"]])
    end

    it "keeps canonical-equal distinct sessions with a time conflict as two events" do
      junior = notice_with
      senior = notice_with("start_time" => "11:00", "year_groups" => ["Year 5"])

      result = run_matcher(fallback_matcher, events: [junior, senior], routines: [], existing_notices: [],
                                             existing_routines: [])

      expect(result[:events].size).to eq(2)
    end

    it "keeps distinct sessions on disjoint years alone (same time) as two events" do
      junior = notice_with
      senior = notice_with("title" => "Swimming Carnivals", "year_groups" => ["Year 5"])

      result = run_matcher(fallback_matcher, events: [junior, senior], routines: [], existing_notices: [],
                                             existing_routines: [])

      expect(result[:events].size).to eq(2)
    end
  end

  describe "intra-batch source_quote consolidation" do
    it "collapses same-date events citing the identical >= #{min_quote_tokens}-token quote under different headings" do
      quote = band_concert_quote
      heading_ev = {
        "title" => "Band Concert", "start_date" => "2026-11-10",
        "source_quote" => quote, "year_groups" => ["Year 3"]
      }
      body_ev = {
        "title" => "Evening Recital", "start_date" => "2026-11-10",
        "source_quote" => quote, "year_groups" => ["Year 3"]
      }

      result = run_matcher(fallback_matcher,
                           events: [heading_ev, body_ev], routines: [], existing_notices: [], existing_routines: [])

      expect(result[:events].size).to eq(1)
      expect(result[:events].first[:event]["title"]).to eq("Band Concert")
      expect(result[:events].first[:event]["mentions"].size).to eq(1)
    end
  end

  describe "intra-batch end_date merge" do
    it "adopts a later end_date from a second mention when first lacks one" do
      first = {
        "title" => "School Camp", "start_date" => "2026-12-10", "end_date" => nil,
        "source_quote" => "School Camp 10 December", "year_groups" => ["Year 3"]
      }
      second = first.merge("end_date" => "2026-12-12", "source_quote" => "Camp runs 10 to 12 December")
      stub_decide(decisions_client, "e0_rel" => score_answer(0.95))

      result = run_matcher(matcher, events: [first, second], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].first[:event]["end_date"]).to eq("2026-12-12")
    end

    it "ignores an earlier incoming end_date than start_date" do
      first = {
        "title" => "School Camp", "start_date" => "2026-12-10", "end_date" => nil,
        "source_quote" => "School Camp 10 December", "year_groups" => ["Year 3"]
      }
      second = first.merge("end_date" => "2026-12-09", "source_quote" => "Camp runs 9 to 10 December")
      stub_decide(decisions_client, "e0_rel" => score_answer(0.95))

      result = run_matcher(matcher, events: [first, second], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].first[:event]["end_date"]).to be_nil
    end
  end

  describe "additional merge edge cases" do
    it "handles intra-batch events without year_groups, with existing end_date, and shorter/no quotes" do
      first = {
        "title" => "School Camp", "start_date" => "2026-12-10", "end_date" => "2026-12-12",
        "source_quote" => "Longer camp quote here", "year_groups" => []
      }
      second = { "title" => "School Camp", "start_date" => "2026-12-10", "source_quote" => "Short" }
      no_quote_a = { "title" => "Library Day", "start_date" => "2026-12-11", "year_groups" => [] }
      no_quote_b = { "title" => "Library Day", "start_date" => "2026-12-11", "year_groups" => [] }
      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95), "e1_rel" => score_answer(0.95),
                  "e2_rel" => score_answer(0.95))

      result = run_matcher(matcher,
                           events: [first, second, no_quote_a, no_quote_b], routines: [],
                           existing_notices: [], existing_routines: [])
      camp = result[:events].find { |entry| entry[:event]["title"] == "School Camp" }[:event]
      expect(camp["end_date"]).to eq("2026-12-12")
      expect(camp["source_quote"]).to eq("Longer camp quote here")
      expect(camp["year_groups"]).to eq([])
      expect(result[:events].size).to eq(2)
    end
  end

  describe "mention cap" do
    it "caps merged mentions at MAX_MENTIONS" do
      events = (1..7).map do |i|
        { "title" => "School Camp", "start_date" => "2026-12-10", "source_quote" => "Quote #{i}" }
      end
      expect(decisions_client).not_to receive(:decide)

      result = run_matcher(fallback_matcher,
                           events: events, routines: [], existing_notices: [], existing_routines: [])

      expect(result[:events].size).to eq(1)
      expect(result[:events].first[:event]["mentions"].size).to eq(described_class::MAX_MENTIONS)
    end
  end
end
