# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/decide_capture_helper"

RSpec.describe SchoolBell::Dedup::DuplicateMatcher do
  include DecideCaptureHelper

  include_context "duplicate matcher fixtures"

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

    it "asks about unmatched items in one call, by made-up ids, and merges what the AI picks" do
      captured, result = run_batch
      questions = captured[:questions]

      serialized = [captured[:input], questions].inspect
      [existing_ev_fp, existing_rt_fp, far_ev_fp].each { |fingerprint| expect(serialized).not_to include(fingerprint) }
      expect(questions.values_at("e0_rel", "e0_dup", "r0_rel", "r0_dup").map { |question| question[:type] })
        .to eq(%w[noul choice noul choice])
      expect(questions["e0_dup"][:criteria].keys).to include("n0", "x0", "new_item")
      expect(questions["e0_dup"][:criteria].keys).not_to include("n1")
      expect(questions["r0_dup"][:criteria].keys).to include("x0", "new_item")
      expect(questions["e0_dup"][:instructions]).to include("cancels, moves or changes a weekly routine is new")
      expect(result).to eq(events: [{ event: new_ev, fingerprint: existing_ev_fp, action: :merge }],
                           routines: [{ routine: new_rt, fingerprint: existing_rt_fp, action: :merge }],
                           dropped: [])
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
                  events: [base_event],
                  existing_notices: existing_notices)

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

    # A weekly one on another weekday is still offered (ADR-029).
    it "offers the AI only routines that run on the event's date" do
      fortnightly = { "repeats" => "fortnightly" }
      routines = {
        "1" => { "end_date" => "2026-09-25" }, "2" => { "end_date" => "2026-12-18" },
        "3" => { "days_of_week" => ["TH"] },
        "4" => fortnightly.merge("fortnight_from" => "2026-11-09"), "5" => fortnightly,
        "6" => fortnightly.merge("fortnight_from" => "2026-11-02"), "7" => { "repeats" => "monthly", "month_week" => 1 }
      }.map do |id, fields|
        { "title" => "Swimming #{id}", "days_of_week" => ["TU"], "fingerprint" => id * 64 }.merge(fields)
      end
      captured = capture_decide(
        decisions_client, "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9)
      )

      run_matcher(matcher, events: [base_event], existing_routines: routines)

      expect(captured[:input][:candidates].map { |c| c[:title] }).to eq(["Swimming 2", "Swimming 3", "Swimming 4"])
    end

    it "ranks a routine and the last saved event into the 250 choices before cutting the list (#33)" do
      notices = ranking_notices(tail_title: "Sports Uniform Gala Evening")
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

      result = run_matcher(matcher, events: [event], existing_notices: notices, existing_routines: existing_routines)

      criteria_keys = captured[:questions]["e0_dup"][:criteria].keys
      expect(criteria_keys).to include("x0", "n#{notices.size - 1}")
      expect(criteria_keys.size).to eq(250)
      expect(result[:events]).to eq([])
      expect(result[:dropped].first.values_at(:reason, :matched_fingerprint)).to eq(["routine_overlap", rt_fp])
    end
  end
end
