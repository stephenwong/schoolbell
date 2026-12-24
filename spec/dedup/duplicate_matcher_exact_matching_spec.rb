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

  high_overlap = SchoolBell::Dedup::DuplicateMatcherFallback::HIGH_OVERLAP
  min_quote_tokens = SchoolBell::Dedup::DuplicateMatcherFallback::MIN_QUOTE_TOKENS

  describe "Step 1: exact fast path" do
    it "merges exact fingerprint matches for events and routines with 0 API calls" do
      ev_fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      rt_fp = described_class.routine_fingerprint(base_routine)

      expect(decisions_client).not_to receive(:decide)

      result = run_matcher(matcher,
                           events: [base_event],
                           routines: [base_routine],
                           existing_notices: [base_event.merge(fingerprint: ev_fp)],
                           existing_routines: [base_routine.merge(fingerprint: rt_fp)])

      expect(result[:events]).to eq([{ event: base_event, fingerprint: ev_fp, action: :merge }])
      expect(result[:routines]).to eq([{ routine: base_routine, fingerprint: rt_fp, action: :merge }])
      expect(result[:dropped]).to eq([])
    end

    it "matches merged notices by exact fingerprint and excludes merged/skipped from Decisions candidates" do
      merged_ev_fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      skipped_ev_fp = "9" * 64
      active_ev_fp = "8" * 64

      new_ev = base_event.merge("title" => "Swimming Gala", "start_date" => "2026-11-11")
      existing_notices = [
        base_event.merge(fingerprint: merged_ev_fp, status: "merged", merged_into: active_ev_fp),
        { "title" => "Skipped Carnival", "start_date" => "2026-11-11", "fingerprint" => skipped_ev_fp,
          "status" => "skipped" },
        { "title" => "Active Carnival", "start_date" => "2026-11-11", "fingerprint" => active_ev_fp,
          "status" => "pending" }
      ]

      captured = capture_decide(
        decisions_client,
        { "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9) }
      )

      result = run_matcher(matcher,
                           events: [base_event, new_ev],
                           routines: [],
                           existing_notices: existing_notices,
                           existing_routines: [])

      captured_questions = captured[:questions]
      expect(result[:events].first)
        .to eq({ event: base_event, fingerprint: active_ev_fp, action: :merge, merged_id: merged_ev_fp })
      criteria_titles = captured_questions["e0_dup"][:criteria].values
      expect(criteria_titles).to include("Active Carnival")
      expect(criteria_titles).not_to include("Swimming Carnival")
      expect(criteria_titles).not_to include("Skipped Carnival")
    end
  end

  describe "merged notice exact-match resolution" do
    it "follows merged_into chain to the active root fingerprint" do
      merged_fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      mid_fp = "c" * 64
      root_fp = "d" * 64
      existing_notices = [
        base_event.merge(fingerprint: merged_fp, status: "merged", merged_into: mid_fp),
        { "title" => "Mid", "fingerprint" => mid_fp, "status" => "merged", "merged_into" => root_fp },
        { "title" => "Root", "fingerprint" => root_fp, "status" => "pending" }
      ]

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher,
                           events: [base_event], routines: [],
                           existing_notices: existing_notices, existing_routines: [])

      expect(result[:events])
        .to eq([{ event: base_event, fingerprint: root_fp, action: :merge, merged_id: merged_fp }])
    end
  end

  describe "canonical_key partition_exact" do
    it "matches canonical_key [normalized_title, start_date] ignoring location/end_time in partition_exact" do
      existing_fp = "a" * 64
      existing_notices = [
        {
          "title" => "Swimming Carnival – Years 3-6",
          "start_date" => "2026-11-10",
          "location" => "Aquatic Centre",
          "fingerprint" => existing_fp,
          "status" => "approved"
        }
      ]
      incoming = {
        "title" => "Swimming Carnival: Years 3-6",
        "start_date" => "2026-11-10",
        "location" => "School Pool",
        "end_time" => "15:00"
      }

      expect(decisions_client).not_to receive(:decide)

      result = run_matcher(matcher,
                           events: [incoming],
                           routines: [],
                           existing_notices: existing_notices,
                           existing_routines: [])

      expect(result[:events]).to eq([{ event: incoming, fingerprint: existing_fp, action: :merge }])
    end
  end

  describe "canonical conflict guards (#9)" do
    # Parameterized conflict fixture (#210): only the conflicting fields vary.
    def notice_with(overrides = {})
      { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "start_time" => "09:00",
        "year_groups" => ["Year 3"], "fingerprint" => "a" * 64, "status" => "pending" }.merge(overrides)
    end

    it "does not canonical-merge same-title/date sessions with conflicting time and disjoint years" do
      existing_fp = "a" * 64
      existing_notices = [notice_with("fingerprint" => existing_fp)]
      incoming = { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "start_time" => "11:00",
                   "year_groups" => ["Year 5"] }

      result = run_matcher(fallback_matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                             existing_routines: [])

      expect(result[:events].first[:action]).to eq(:possible_duplicate)
      expect(result[:events].first[:event]["possible_duplicate_of"]).to eq(existing_fp)
    end

    it "does not canonical-merge on time conflict alone" do
      existing_fp = "a" * 64
      existing_notices = [notice_with("fingerprint" => existing_fp)]

      by_time = { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "start_time" => "11:00",
                  "year_groups" => ["Year 3"] }
      result = run_matcher(fallback_matcher, events: [by_time], routines: [], existing_notices: existing_notices,
                                             existing_routines: [])
      expect(result[:events].first[:action]).to eq(:possible_duplicate)
    end

    it "does not canonical-merge on year conflict alone" do
      existing_fp = "a" * 64
      existing_notices = [notice_with("fingerprint" => existing_fp)]

      by_years = { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "start_time" => "09:00",
                   "year_groups" => ["Year 5"] }
      result = run_matcher(fallback_matcher, events: [by_years], routines: [], existing_notices: existing_notices,
                                             existing_routines: [])
      expect(result[:events].first[:action]).to eq(:possible_duplicate)
    end

    it "still canonical-merges a Year 3 existing notice with a Whole School incoming (superset wildcard)" do
      existing_fp = "a" * 64
      existing_notices = [
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10",
          "year_groups" => ["Year 3"], "location" => "Pool", "fingerprint" => existing_fp, "status" => "pending" }
      ]
      incoming = { "title" => "Swimming Carnival", "start_date" => "2026-11-10",
                   "year_groups" => ["Whole School"], "location" => "School Pool" }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first).to eq({ event: incoming, fingerprint: existing_fp, action: :merge })
    end
  end

  it "keeps two sessions apart when the saved event has no time yet" do
    interviews = { "title" => "Parent Teacher Interviews", "start_date" => "2026-11-10" }
    saved = interviews.merge("fingerprint" => "a" * 64, "year_groups" => [])
    sessions = [%w[1 09:00], %w[5 13:00]].map do |year, time|
      interviews.merge("start_time" => time, "year_groups" => ["Year #{year}"])
    end

    result = run_matcher(fallback_matcher, events: sessions, existing_notices: [saved])

    expect(result[:events].map { |entry| entry[:action] }).to eq(%i[merge possible_duplicate])
  end

  it "keeps two sessions apart when the event without a time was merged into another one" do
    interviews = { "title" => "Parent Teacher Interviews", "start_date" => "2026-11-10" }
    kept = interviews.merge("title" => "Interviews", "fingerprint" => "a" * 64, "status" => "pending")
    merged = interviews.merge("fingerprint" => "b" * 64, "status" => "merged", "merged_into" => "a" * 64)
    sessions = [%w[1 09:00], %w[5 13:00]].map do |year, time|
      interviews.merge("start_time" => time, "year_groups" => ["Year #{year}"])
    end

    result = run_matcher(fallback_matcher, events: sessions, existing_notices: [kept, merged])

    expect(result[:events].map { |entry| entry[:action] }).to eq(%i[merge possible_duplicate])
  end

  it "matches a range of years to the same years listed one by one" do
    carnival = { "title" => "Carnival", "start_date" => "2026-11-10" }
    band = { "title" => "Band", "days_of_week" => ["TU"] }
    listed = ["Year 3", "Year 4"]

    result = run_matcher(fallback_matcher,
                         events: [carnival.merge("year_groups" => listed)],
                         routines: [band.merge("year_groups" => listed)],
                         existing_notices: [carnival.merge("fingerprint" => "a" * 64, "year_groups" => ["Years 3-4"])],
                         existing_routines: [band.merge("fingerprint" => "b" * 64, "year_groups" => ["Stage 2"])])

    expect(result.values_at(:events, :routines).flatten.map { |entry| entry.slice(:action, :fingerprint) })
      .to eq([{ action: :merge, fingerprint: "a" * 64 }, { action: :merge, fingerprint: "b" * 64 }])
  end

  describe "exact into skipped vs active canonical (#54)" do
    let(:active_fp) { "b" * 64 }

    def active_twin
      { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "start_time" => "09:00",
        "location" => "School Pool", "year_groups" => ["Year 3", "Year 4"],
        "fingerprint" => "b" * 64, "status" => "pending" }
    end

    it "merges to the active canonical twin instead of a skipped exact fingerprint" do
      exact_fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      existing_notices = [base_event.merge(fingerprint: exact_fp, status: "skipped"), active_twin]

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [base_event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(active_fp)
      expect(result[:events].first[:action]).to eq(:merge)
    end

    it "merges to the active canonical twin when the exact fingerprint merges into a skipped root" do
      exact_fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      skipped_fp = "9" * 64
      existing_notices = [
        base_event.merge(fingerprint: exact_fp, status: "merged", merged_into: skipped_fp),
        { "title" => "Skipped Root", "fingerprint" => skipped_fp, "status" => "skipped" },
        active_twin
      ]

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [base_event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(active_fp)
    end

    it "still merges to a lone skipped exact fingerprint when no active canonical twin exists" do
      exact_fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      existing_notices = [base_event.merge(fingerprint: exact_fp, status: "skipped")]

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [base_event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(exact_fp)
    end
  end

  describe "routine canonical partition_exact (#53)" do
    it "merges a lower-case/duplicate-year incoming routine to the stored fingerprint without Decisions" do
      stored_routine = { "title" => "Sports Uniform Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"] }
      stored_fp = SchoolBell::Dedup::Deduper.routine_fingerprint(stored_routine)
      existing_routines = [stored_routine.merge(fingerprint: stored_fp, status: "pending")]
      incoming = { "title" => "Sports Uniform Day", "days_of_week" => ["tu"],
                   "year_groups" => ["year 3", "Year 3"] }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [], routines: [incoming], existing_notices: [],
                                    existing_routines: existing_routines)
      expect(result[:routines].first).to eq({ routine: incoming, fingerprint: stored_fp, action: :merge })
    end
  end

  describe "routine exact into skipped vs active canonical (#53+#54)" do
    let(:active_fp) { "b" * 64 }

    def active_routine_twin
      { "title" => "Sports Uniform Day", "days_of_week" => ["TU"], "year_groups" => ["year 3"],
        "fingerprint" => "b" * 64, "status" => "pending" }
    end

    it "merges to the active canonical twin instead of a skipped exact routine fingerprint" do
      skipped_routine = { "title" => "Sports Uniform Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"] }
      exact_fp = SchoolBell::Dedup::Deduper.routine_fingerprint(skipped_routine)
      existing_routines = [skipped_routine.merge(fingerprint: exact_fp, status: "skipped"), active_routine_twin]
      incoming = skipped_routine.dup

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [], routines: [incoming], existing_notices: [],
                                    existing_routines: existing_routines)
      expect(result[:routines].first[:fingerprint]).to eq(active_fp)
      expect(result[:routines].first[:action]).to eq(:merge)
    end

    it "merges to the active canonical twin when the exact routine fingerprint merges into a skipped root" do
      skipped_routine = { "title" => "Sports Uniform Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"] }
      exact_fp = SchoolBell::Dedup::Deduper.routine_fingerprint(skipped_routine)
      skipped_fp = "9" * 64
      existing_routines = [
        skipped_routine.merge(fingerprint: exact_fp, status: "merged", merged_into: skipped_fp),
        { "title" => "Skipped Root", "fingerprint" => skipped_fp, "status" => "skipped" },
        active_routine_twin
      ]
      incoming = skipped_routine.dup

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [], routines: [incoming], existing_notices: [],
                                    existing_routines: existing_routines)
      expect(result[:routines].first[:fingerprint]).to eq(active_fp)
      expect(result[:routines].first[:action]).to eq(:merge)
    end

    it "still merges to a lone skipped exact routine fingerprint when no active canonical twin exists" do
      skipped_routine = { "title" => "Sports Uniform Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"] }
      exact_fp = SchoolBell::Dedup::Deduper.routine_fingerprint(skipped_routine)
      existing_routines = [skipped_routine.merge(fingerprint: exact_fp, status: "skipped")]
      incoming = skipped_routine.dup

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [], routines: [incoming], existing_notices: [],
                                    existing_routines: existing_routines)
      expect(result[:routines].first[:fingerprint]).to eq(exact_fp)
      expect(result[:routines].first[:action]).to eq(:merge)
    end
  end

  describe "canonical index tie-break (#115)" do
    def canonical_candidates(first_fp, second_fp)
      [
        { "title" => "Swimming Carnival – Years 3-6", "start_date" => "2026-11-10", "location" => "Pool A",
          "fingerprint" => first_fp, "status" => "pending" },
        { "title" => "Swimming Carnival: Years 3-6", "start_date" => "2026-11-10", "location" => "Pool B",
          "fingerprint" => second_fp, "status" => "pending" }
      ]
    end

    it "pins the first-seen pending candidate in both input orders" do
      incoming = { "title" => "Swimming Carnival Years 3-6", "start_date" => "2026-11-10" }
      a_fp = "a" * 64
      b_fp = "b" * 64

      expect(decisions_client).not_to receive(:decide)
      result_ab = run_matcher(matcher, events: [incoming], routines: [],
                                       existing_notices: canonical_candidates(a_fp, b_fp), existing_routines: [])
      expect(result_ab[:events].first[:fingerprint]).to eq(a_fp)

      result_ba = run_matcher(matcher, events: [incoming], routines: [],
                                       existing_notices: canonical_candidates(a_fp, b_fp).reverse,
                                       existing_routines: [])
      expect(result_ba[:events].first[:fingerprint]).to eq(b_fp)
    end
  end

  describe "deterministic pre-Decisions matching" do
    let(:quote) { band_concert_quote }

    # Parameterized quote-notice fixture (#210): only the varied field
    # (title, fingerprint, status, quote, guards) differs per example.
    def notice_with(overrides = {})
      { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => quote,
        "fingerprint" => "a" * 64, "status" => "pending" }.merge(overrides)
    end

    def stub_new_item
      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9))
    end

    it "merges reordered titles with token overlap >= #{high_overlap} without calling Decisions" do
      existing_fp = "a" * 64
      existing_notices = [
        { "title" => "School Band Semester 2 Concert", "start_date" => "2026-11-10",
          "fingerprint" => existing_fp, "status" => "pending" }
      ]
      incoming = { "title" => "Semester 2 School Band Concert", "start_date" => "2026-11-10" }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events]).to eq([{ event: incoming, fingerprint: existing_fp, action: :merge }])
    end

    it "merges & vs and title variants without calling Decisions" do
      existing_fp = "b" * 64
      existing_notices = [
        { "title" => "Band & Choir Night", "start_date" => "2026-11-10",
          "fingerprint" => existing_fp, "status" => "pending" }
      ]
      incoming = { "title" => "Band and Choir Night", "start_date" => "2026-11-10" }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:merge)
      expect(result[:events].first[:fingerprint]).to eq(existing_fp)
    end

    it "merges events sharing an identical >= #{min_quote_tokens}-token source_quote without calling Decisions" do
      existing_fp = "c" * 64
      existing_notices = [notice_with("fingerprint" => existing_fp)]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => quote }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].size).to eq(1)
      expect(result[:events].first[:action]).to eq(:merge)
      expect(result[:events].first[:fingerprint]).to eq(existing_fp)
      expect(result[:events].first[:event]["title"]).to eq("Band Evening Recital")
    end

    it "prefers the approved candidate on an equal token-score tie regardless of notice order" do
      pending_fp = "a" * 64
      approved_fp = "b" * 64
      existing_notices = [
        { "title" => "Band Concert Semester 2", "start_date" => "2026-11-10",
          "fingerprint" => pending_fp, "status" => "pending" },
        { "title" => "Concert Band Semester 2", "start_date" => "2026-11-10",
          "fingerprint" => approved_fp, "status" => "approved" }
      ]
      incoming = { "title" => "Semester 2 Band Concert", "start_date" => "2026-11-10" }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(approved_fp)
    end

    it "counts quote claimants only among guard-passing candidates" do
      kept_fp = "a" * 64
      rejected_fp = "b" * 64
      existing_notices = [
        notice_with("year_groups" => ["Year 5"], "fingerprint" => rejected_fp),
        notice_with("title" => "Evening Concert", "year_groups" => ["Year 3"], "fingerprint" => kept_fp)
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                   "source_quote" => quote, "year_groups" => ["Year 3"] }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(kept_fp)
      expect(result[:events].first[:action]).to eq(:merge)
    end

    it "does not deterministically merge reordered titles on a different date" do
      existing_notices = [
        { "title" => "School Band Semester 2 Concert", "start_date" => "2026-11-10",
          "fingerprint" => "a" * 64, "status" => "pending" }
      ]
      incoming = { "title" => "Semester 2 School Band Concert", "start_date" => "2026-11-12" }

      stub_new_item
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    [{ "status" => "skipped" }, { "status" => "merged", "merged_into" => "c" * 64 }].each do |state|
      it "does not deterministically merge into a #{state["status"]} notice sharing the quote" do
        incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => quote }

        stub_new_item
        result = run_matcher(matcher, events: [incoming], existing_notices: [notice_with(state)])
        expect(result[:events].first[:action]).to eq(:new)
      end
    end

    it "rejects quote merges on disjoint year_groups" do
      existing = notice_with("start_time" => "09:00", "year_groups" => ["Year 3"])

      stub_new_item
      by_years = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                   "source_quote" => quote, "year_groups" => ["Year 5"] }
      result = run_matcher(matcher, events: [by_years], routines: [], existing_notices: [existing],
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects quote merges on conflicting start_times" do
      existing = notice_with("start_time" => "09:00", "year_groups" => ["Year 3"])

      stub_new_item
      by_time = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                  "source_quote" => quote, "start_time" => "10:00", "year_groups" => ["Year 3"] }
      result = run_matcher(matcher, events: [by_time], routines: [], existing_notices: [existing],
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects quotes under #{min_quote_tokens} tokens" do
      short_quote = quote_with_tokens(SchoolBell::Dedup::DuplicateMatcherFallback::MIN_QUOTE_TOKENS - 1)
      short_existing = [notice_with("source_quote" => short_quote)]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => short_quote }

      stub_new_item
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: short_existing,
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects ambiguous multi-claimant quotes" do
      ambiguous_existing = [
        notice_with,
        notice_with("title" => "Evening Concert", "fingerprint" => "b" * 64)
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => quote }

      stub_new_item
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: ambiguous_existing,
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects quote merges when different mentions match different candidates" do
      other_quote = "Choir members should arrive at the hall by four thirty for warm up exercises"
      existing_notices = [
        notice_with,
        notice_with("title" => "Choir Evening", "source_quote" => other_quote, "fingerprint" => "b" * 64)
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                   "mentions" => [{ "quote" => quote }, { "quote" => other_quote }] }

      stub_new_item
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects single-token token-only matches deterministically" do
      existing_notices = [
        { "title" => "School Mass", "start_date" => "2026-11-10",
          "fingerprint" => "a" * 64, "status" => "pending" }
      ]
      incoming = { "title" => "Mass", "start_date" => "2026-11-10" }

      stub_new_item
      result = run_matcher(matcher, events: [incoming], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end
  end

  describe "merged cycle resolution" do
    it "resolves merged cycles safely" do
      fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      cycle = [
        base_event.merge(fingerprint: fp, status: "merged", merged_into: "b" * 64),
        base_event.merge(fingerprint: "b" * 64, status: "merged", merged_into: fp)
      ]
      result = run_matcher(matcher, events: [base_event], routines: [], existing_notices: cycle, existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(fp)
    end

    it "resolves a missing merged_into target safely" do
      fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      dangling = [base_event.merge(fingerprint: fp, status: "merged", merged_into: "c" * 64)]
      result = run_matcher(matcher, events: [base_event], routines: [],
                                    existing_notices: dangling, existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq("c" * 64)
    end

    it "resolves a merged notice with no merged_into target to itself" do
      merged_fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
      existing_notices = [base_event.merge(fingerprint: merged_fp, status: "merged")]

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher, events: [base_event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])

      expect(result[:events]).to eq([{ event: base_event, fingerprint: merged_fp, action: :merge }])
    end
  end

  describe "routine canonical index edge cases" do
    let(:routine_fields) do
      { "title" => "Sports Uniform Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"] }
    end

    it "skips existing routines whose canonical title normalizes to empty" do
      existing_routines = [
        { "title" => "The", "days_of_week" => ["TU"], "year_groups" => ["Year 3"],
          "fingerprint" => "a" * 64, "status" => "pending" }
      ]
      incoming = routine_fields.merge("title" => "And")

      result = run_matcher(fallback_matcher, events: [], routines: [incoming], existing_notices: [],
                                             existing_routines: existing_routines)

      expect(result[:routines].first[:action]).to eq(:new)
      expect(result[:routines].first[:fingerprint]).to eq(described_class.routine_fingerprint(incoming))
    end

    it "merges a canonical routine match to the shared root of several merged routines" do
      root_fp = "c" * 64
      existing_routines = [
        routine_fields.merge(fingerprint: "a" * 64, status: "merged", merged_into: root_fp),
        routine_fields.merge(fingerprint: "b" * 64, status: "merged", merged_into: root_fp),
        routine_fields.merge(fingerprint: root_fp, status: "pending")
      ]
      incoming = routine_fields.merge("days_of_week" => ["tu"])

      result = run_matcher(fallback_matcher, events: [], routines: [incoming], existing_notices: [],
                                             existing_routines: existing_routines)

      expect(result[:routines].first).to eq({ routine: incoming, fingerprint: root_fp, action: :merge })
    end

    it "excludes merged routines whose resolved root is skipped from the canonical index" do
      # Behavioral equivalent of the deleted build_routine_canonical_index
      # probe (#207): the merged routine resolves to a skipped root, so
      # the canonical index excludes it. Through the Decisions-enabled
      # matcher that is observable — no canonical merge happens, the
      # routine reaches Decisions, and a new_item answer keeps it new
      # (the pure-fallback matcher would token-merge it instead).
      existing_routines = [
        routine_fields.merge(fingerprint: "a" * 64, status: "merged", merged_into: "b" * 64),
        routine_fields.merge(fingerprint: "b" * 64, status: "skipped")
      ]
      incoming = routine_fields.merge("days_of_week" => ["tu"])

      stub_decide(decisions_client,
                  "r0_rel" => score_answer(0.95), "r0_dup" => choice_answer("new_item", 0.9))
      result = run_matcher(matcher, events: [], routines: [incoming], existing_notices: [],
                                    existing_routines: existing_routines)

      expect(result[:routines].first[:action]).to eq(:new)
      expect(result[:routines].first[:fingerprint]).to eq(described_class.routine_fingerprint(incoming))
    end
  end
end
