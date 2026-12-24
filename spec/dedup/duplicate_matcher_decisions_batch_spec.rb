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

  max_choice_options = SchoolBell::Dedup::DuplicateMatcher::MAX_CHOICE_OPTIONS

  # Ranking fixture generator (#206): counts derive from the choice cap
  # (the default exceeds it by a small excess), and the tail title sits
  # at the derived last index, so raising the cap cannot silently make
  # the truncation examples vacuous.
  def ranking_notices(count: SchoolBell::Dedup::DuplicateMatcher::MAX_CHOICE_OPTIONS + 10, tail_title: nil)
    (0...count).map do |i|
      title = i == count - 1 && tail_title ? tail_title : "Notice Number #{i}"
      { "title" => title, "start_date" => "2026-11-10", "fingerprint" => format("%064d", i) }
    end
  end

  describe "Step 2 & 3: Decisions API batch" do
    let(:existing_ev_fp) { "a" * 64 }
    let(:existing_rt_fp) { "b" * 64 }
    let(:far_ev_fp) { "c" * 64 }
    let(:new_ev) { base_event.merge("title" => "Annual Swim Carnival") }
    let(:new_rt) { base_routine.merge("title" => "PE Uniform") }
    let(:batch_existing_notices) do
      [
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "fingerprint" => existing_ev_fp },
        { "title" => "Term 1 Picnic", "start_date" => "2026-02-01", "fingerprint" => far_ev_fp }
      ]
    end
    let(:batch_existing_routines) do
      [
        { "title" => "Sports Uniform", "days_of_week" => ["TU"],
          "year_groups" => ["Year 3"], "fingerprint" => existing_rt_fp }
      ]
    end
    let(:batch_answers) do
      {
        "e0_rel" => score_answer(0.95),
        "e0_dup" => choice_answer("n0", 0.92),
        "r0_rel" => score_answer(0.91),
        "r0_dup" => choice_answer("x0", 0.88)
      }
    end

    # Re-arms the once-only capture_decide for each split example (#211).
    def run_batch
      captured = capture_decide(decisions_client, batch_answers)
      result = run_matcher(matcher,
                           events: [new_ev], routines: [new_rt],
                           existing_notices: batch_existing_notices,
                           existing_routines: batch_existing_routines)
      [captured, result]
    end

    it "batches unmatched items into one call and never exposes raw fingerprints (opacity)" do
      captured, = run_batch

      serialized = [captured[:input], captured[:questions]].inspect
      expect(serialized).not_to include(existing_ev_fp)
      expect(serialized).not_to include(existing_rt_fp)
      expect(serialized).not_to include(far_ev_fp)
    end

    it "asks noul/choice questions with opaque criteria ids, excluding the far notice (shape)" do
      captured, = run_batch
      captured_questions = captured[:questions]

      expect(captured_questions["e0_rel"][:type]).to eq("noul")
      expect(captured_questions["e0_dup"][:type]).to eq("choice")
      expect(captured_questions["e0_dup"][:criteria].keys).to include("n0", "x0", "new_item")
      expect(captured_questions["e0_dup"][:criteria].keys).not_to include("n1")

      expect(captured_questions["r0_rel"][:type]).to eq("noul")
      expect(captured_questions["r0_dup"][:type]).to eq("choice")
      expect(captured_questions["r0_dup"][:criteria].keys).to include("x0", "new_item")
    end

    it "merges the event and routine Decisions picks (outcome)" do
      _, result = run_batch

      expect(result[:events]).to eq([{ event: new_ev, fingerprint: existing_ev_fp, action: :merge }])
      expect(result[:routines]).to eq([{ routine: new_rt, fingerprint: existing_rt_fp, action: :merge }])
      expect(result[:dropped]).to eq([])
    end

    it "sends only shortlisted candidate summaries in the Decisions input" do
      existing_notices = [
        { "title" => "Term 1 Picnic", "start_date" => "2026-02-01", "fingerprint" => "a" * 64 },
        { "title" => "Swimming Carnival", "start_date" => "2026-11-12", "fingerprint" => "b" * 64 }
      ]
      captured = capture_decide(
        decisions_client,
        "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9)
      )

      run_matcher(matcher,
                  events: [base_event], routines: [],
                  existing_notices: existing_notices, existing_routines: [])

      expect(captured[:input][:candidates].map { |c| c[:title] }).to eq(["Swimming Carnival"])
    end

    it "tells the AI each event's date, and each routine's name, days and years" do
      captured = capture_decide(decisions_client, batch_answers.merge("e0_dup" => choice_answer("new_item", 0.9)))
      run_matcher(matcher, events: [new_ev], routines: [new_rt], existing_routines: batch_existing_routines,
                           existing_notices: batch_existing_notices)

      input = captured[:input]
      expect(input[:new_events].first).to include(start_date: "2026-11-10", start_time: "09:00")
      expect(input[:new_routines]).to eq([{ id: "r0", kind: "routine", title: "PE Uniform",
                                            year_groups: ["year 3", "year 4"], days_of_week: ["TU"] }])
      expect(input[:candidates]).to include(
        { id: "n0", kind: "event", title: "Swimming Carnival", year_groups: [], start_date: "2026-11-10" },
        { id: "x0", kind: "routine", title: "Sports Uniform", year_groups: ["year 3"], days_of_week: ["TU"] }
      )
    end

    it "offers the AI only routines that run on the event's date" do
      routines = [%w[1 2026-09-25], %w[2 2026-12-18]].map do |id, end_date|
        { "title" => "Swimming #{id}", "days_of_week" => ["TU"], "end_date" => end_date, "fingerprint" => id * 64 }
      end
      captured = capture_decide(
        decisions_client, "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9)
      )

      run_matcher(matcher, events: [base_event], existing_routines: routines)

      expect(captured[:input][:candidates].map { |c| c[:title] }).to eq(["Swimming 2"])
    end

    it "ranks a relevant routine into the shortlist before truncating at #{max_choice_options + 10} notices (#33)" do
      notices = ranking_notices
      rt_fp = "d" * 64
      existing_routines = [
        { "title" => "Sports Uniform", "days_of_week" => ["TU"], "year_groups" => ["Year 5"],
          "fingerprint" => rt_fp }
      ]
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10", "year_groups" => ["Year 3"] }

      captured = capture_decide(
        decisions_client,
        "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("x0", 0.91)
      )

      result = run_matcher(matcher, events: [event], routines: [], existing_notices: notices,
                                    existing_routines: existing_routines)

      criteria_keys = captured[:questions]["e0_dup"][:criteria].keys
      expect(criteria_keys).to include("x0")
      expect(criteria_keys.size).to be <= described_class::MAX_CHOICE_OPTIONS
      expect(result[:events]).to eq([])
      expect(result[:dropped].first[:reason]).to eq("routine_overlap")
      expect(result[:dropped].first[:matched_fingerprint]).to eq(rt_fp)
    end

    it "ranks a tail matching notice into the shortlist before truncating (#33)" do
      notices = ranking_notices(tail_title: "Sports Uniform Gala Evening")
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10", "year_groups" => ["Year 3"] }

      captured = capture_decide(
        decisions_client,
        "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9)
      )

      run_matcher(matcher, events: [event], routines: [], existing_notices: notices, existing_routines: [])

      expect(captured[:questions]["e0_dup"][:criteria].keys).to include("n#{notices.size - 1}")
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
        "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9)
      )

      result = run_matcher(matcher, events: [event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])

      expect(captured[:questions]["e0_dup"][:criteria].keys).to eq(%w[n1 n0 new_item])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "tells the AI that news about a routine is new" do
      captured = capture_decide(
        decisions_client, "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9)
      )
      carnival = { "title" => "Swimming Carnival", "start_date" => "2026-11-10" }
      saved = carnival.merge("title" => "Athletics Carnival", "fingerprint" => "a" * 64, "status" => "pending")
      run_matcher(matcher, events: [carnival], routines: [], existing_notices: [saved], existing_routines: [])

      expect(captured[:questions]["e0_dup"][:instructions])
        .to include("cancels, moves or changes a weekly routine is new")
    end

    it "caps choice options at MAX_CHOICE_OPTIONS" do
      notices = ranking_notices

      captured = capture_decide(
        decisions_client,
        "e0_rel" => score_answer(0.9), "e0_dup" => choice_answer("new_item", 0.9)
      )

      run_matcher(matcher, events: [base_event], routines: [], existing_notices: notices, existing_routines: [])

      captured_questions = captured[:questions]
      expect(captured_questions["e0_dup"][:criteria].size).to eq(250)
    end
  end
end
