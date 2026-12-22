# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/decisions_client"
require_relative "../../lib/calendar/duplicate_matcher"
require_relative "../../lib/security/log_redactor"
require_relative "../support/decide_capture_helper"

RSpec.describe SchoolBell::Calendar::DuplicateMatcher do
  include DecideCaptureHelper

  let(:decisions_client) { instance_double(SchoolBell::Extraction::DecisionsClient) }
  let(:matcher) { described_class.new(decisions_client: decisions_client, enabled: true) }

  let(:base_event) do
    {
      "title" => "Swimming Carnival",
      "start_date" => "2026-11-10",
      "start_time" => "09:00",
      "location" => "Aquatic Centre",
      "year_groups" => ["Year 3", "Year 4"]
    }
  end

  let(:base_routine) do
    {
      "title" => "Sports Uniform Day",
      "days_of_week" => ["TU"],
      "year_groups" => ["Year 3", "Year 4"]
    }
  end

  describe "Step 2 & 3: Decisions API batch" do
    it "batches unmatched items into one call with opaque IDs and never exposes raw fingerprints" do
      existing_ev_fp = "a" * 64
      existing_rt_fp = "b" * 64
      far_ev_fp = "c" * 64

      new_ev = base_event.merge("title" => "Annual Swim Carnival")
      new_rt = base_routine.merge("title" => "PE Uniform")

      existing_notices = [
        { "title" => "Swimming Carnival", "start_date" => "2026-11-12", "fingerprint" => existing_ev_fp },
        { "title" => "Term 1 Picnic", "start_date" => "2026-02-01", "fingerprint" => far_ev_fp }
      ]
      existing_routines = [
        { "title" => "Sports Uniform", "days_of_week" => ["TU"],
          "year_groups" => ["Year 3"], "fingerprint" => existing_rt_fp }
      ]

      captured = capture_decide(
        decisions_client,
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "choice" => "n0", "confidence" => 0.92 },
          "r0_rel" => { "score" => 0.91 },
          "r0_dup" => { "choice" => "x0", "confidence" => 0.88 }
        }
      )

      result = matcher.match_all(
        events: [new_ev],
        routines: [new_rt],
        existing_notices: existing_notices,
        existing_routines: existing_routines
      )

      captured_input = captured[:input]
      captured_questions = captured[:questions]
      serialized = [captured_input, captured_questions].inspect
      expect(serialized).not_to include(existing_ev_fp)
      expect(serialized).not_to include(existing_rt_fp)
      expect(serialized).not_to include(far_ev_fp)

      expect(captured_questions["e0_rel"][:type]).to eq("noul")
      expect(captured_questions["e0_dup"][:type]).to eq("choice")
      expect(captured_questions["e0_dup"][:criteria].keys).to include("n0", "x0", "new_item")
      expect(captured_questions["e0_dup"][:criteria].keys).not_to include("n1")

      expect(captured_questions["r0_rel"][:type]).to eq("noul")
      expect(captured_questions["r0_dup"][:type]).to eq("choice")
      expect(captured_questions["r0_dup"][:criteria].keys).to include("x0", "new_item")

      expect(result[:events]).to eq([{ event: new_ev, fingerprint: existing_ev_fp, action: :merge }])
      expect(result[:routines]).to eq([{ routine: new_rt, fingerprint: existing_rt_fp, action: :merge }])
      expect(result[:dropped]).to eq([])
    end

    it "sends only shortlisted candidate summaries in the Decisions input" do
      existing_notices = [
        { "title" => "Term 1 Picnic", "start_date" => "2026-02-01", "fingerprint" => "a" * 64 },
        { "title" => "Swimming Carnival", "start_date" => "2026-11-12", "fingerprint" => "b" * 64 }
      ]
      captured = nil
      allow(decisions_client).to receive(:decide) do |input:, **|
        captured = input
        { "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 } }
      end

      matcher.match_all(
        events: [base_event], routines: [],
        existing_notices: existing_notices, existing_routines: []
      )

      expect(captured[:candidates].map { |c| c[:title] }).to eq(["Swimming Carnival"])
    end

    it "ranks a relevant routine into the shortlist before truncating at 260 notices (#33)" do
      notices = (0...260).map do |i|
        { "title" => "Notice Number #{i}", "start_date" => "2026-11-10", "fingerprint" => format("%064d", i) }
      end
      rt_fp = "d" * 64
      existing_routines = [
        { "title" => "Sports Uniform", "days_of_week" => ["TU"], "year_groups" => ["Year 5"],
          "fingerprint" => rt_fp }
      ]
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10", "year_groups" => ["Year 3"] }

      captured = capture_decide(
        decisions_client,
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "choice" => "x0", "confidence" => 0.91 }
        }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: notices,
                                 existing_routines: existing_routines)

      criteria_keys = captured[:questions]["e0_dup"][:criteria].keys
      expect(criteria_keys).to include("x0")
      expect(criteria_keys.size).to be <= described_class::MAX_CHOICE_OPTIONS
      expect(result[:events]).to eq([])
      expect(result[:dropped].first[:reason]).to eq("routine_overlap")
      expect(result[:dropped].first[:matched_fingerprint]).to eq(rt_fp)
    end

    it "ranks a tail matching notice into the shortlist before truncating (#33)" do
      notices = (0...260).map do |i|
        title = i == 259 ? "Sports Uniform Gala Evening" : "Notice Number #{i}"
        { "title" => title, "start_date" => "2026-11-10", "fingerprint" => format("%064d", i) }
      end
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10", "year_groups" => ["Year 3"] }

      captured = capture_decide(
        decisions_client,
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 }
        }
      )

      matcher.match_all(events: [event], routines: [], existing_notices: notices, existing_routines: [])

      expect(captured[:questions]["e0_dup"][:criteria].keys).to include("n259")
    end

    it "ranks an approved notice ahead of an equal-similarity pending notice in the shortlist" do
      existing_notices = [
        { "title" => "Carnival Swimming", "start_date" => "2026-11-10", "fingerprint" => "a" * 64,
          "status" => "pending" },
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "fingerprint" => "b" * 64,
          "status" => "approved" }
      ]
      event = { "title" => "Swimming Carnival Gala Evening", "start_date" => "2026-11-10" }

      captured = capture_decide(
        decisions_client,
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 }
        }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])

      expect(captured[:questions]["e0_dup"][:criteria].keys).to eq(%w[n1 n0 new_item])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "caps choice options at MAX_CHOICE_OPTIONS" do
      notices = (0..300).map do |i|
        { "title" => "Event #{i}", "start_date" => "2026-11-10", "fingerprint" => format("%064d", i) }
      end

      captured = capture_decide(
        decisions_client,
        { "e0_rel" => { "score" => 0.9 }, "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 } }
      )

      matcher.match_all(events: [base_event], routines: [], existing_notices: notices, existing_routines: [])

      captured_questions = captured[:questions]
      expect(captured_questions["e0_dup"][:criteria].size).to be <= described_class::MAX_CHOICE_OPTIONS
    end
  end
end
