# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/decide_capture_helper"

RSpec.describe SchoolBell::Dedup::DuplicateMatcher do
  include DecideCaptureHelper

  include_context "duplicate matcher fixtures"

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
                           existing_notices: existing_notices)

      captured_questions = captured[:questions]
      expect(result[:events].first)
        .to eq({ event: base_event, fingerprint: active_ev_fp, action: :merge, merged_id: merged_ev_fp })
      criteria_titles = captured_questions["e0_dup"][:criteria].values
      expect(criteria_titles).to include("Active Carnival")
      expect(criteria_titles).not_to include("Swimming Carnival")
      expect(criteria_titles).not_to include("Skipped Carnival")
    end
  end

  it "follows merged_into from an exact match to the event that was kept, stopping at a gap or a loop" do
    fp = SchoolBell::Dedup::Deduper.fingerprint(base_event)
    merged = ->(id, into) { { "title" => "Mid", "fingerprint" => id, "status" => "merged", "merged_into" => into } }
    copy = ->(into) { base_event.merge(fingerprint: fp, status: "merged", merged_into: into) }
    saved = {
      "a chain" => [copy.call("c" * 64), merged.call("c" * 64, "d" * 64),
                    { "title" => "Root", "fingerprint" => "d" * 64, "status" => "pending" }],
      "a loop" => [copy.call("b" * 64), merged.call("b" * 64, fp)],
      "a missing target" => [copy.call("c" * 64)],
      "no target" => [copy.call(nil)]
    }
    expect(decisions_client).not_to receive(:decide)

    kept = saved.transform_values do |notices|
      run_matcher(matcher, events: [base_event], existing_notices: notices)[:events].first[:fingerprint]
    end

    expect(kept).to eq("a chain" => "d" * 64, "a loop" => fp, "a missing target" => "c" * 64, "no target" => fp)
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
                           existing_notices: existing_notices)

      expect(result[:events]).to eq([{ event: incoming, fingerprint: existing_fp, action: :merge }])
    end
  end

  describe "canonical conflict guards (#9)" do
    # Parameterized conflict fixture (#210): only the conflicting fields vary.
    def notice_with(overrides = {})
      { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "start_time" => "09:00",
        "year_groups" => ["Year 3"], "fingerprint" => "a" * 64, "status" => "pending" }.merge(overrides)
    end

    it "does not canonical-merge on a time conflict, or a year conflict, alone" do
      outcomes = { "time" => { "start_time" => "11:00" }, "years" => { "year_groups" => ["Year 5"] } }
                 .transform_values do |change|
        incoming = notice_with(change).except("fingerprint", "status")
        entry = run_matcher(fallback_matcher, events: [incoming], existing_notices: [notice_with])[:events].first
        [entry[:action], entry[:event]["possible_duplicate_of"]]
      end

      flagged = [:possible_duplicate, "a" * 64]
      expect(outcomes).to eq("time" => flagged, "years" => flagged)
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
      result = run_matcher(matcher, events: [incoming], existing_notices: existing_notices)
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

  describe "an exact match that a parent skipped, beside an active twin (#53, #54)" do
    let(:routine) { { "title" => "Sports Uniform Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"] } }
    let(:twin) { { "fingerprint" => "b" * 64, "status" => "pending" } }
    let(:kinds) do
      { events: [base_event, SchoolBell::Dedup::Deduper.fingerprint(base_event),
                 base_event.merge("location" => "School Pool")],
        routines: [routine, SchoolBell::Dedup::Deduper.routine_fingerprint(routine),
                   routine.merge("year_groups" => ["year 3"])] }
    end

    # The block gives the saved copies, from the incoming item's ID and its active twin.
    def matched
      expect(decisions_client).not_to receive(:decide)
      kinds.to_h do |kind, (item, id, active)|
        existing = yield(item, id, active.merge(twin))
        key = kind == :events ? :existing_notices : :existing_routines
        entry = run_matcher(matcher, kind => [item], key => existing)[kind].first
        [kind, entry.values_at(:action, :fingerprint)]
      end
    end

    def all_matched(fingerprints) = fingerprints.transform_values { |fingerprint| [:merge, fingerprint] }

    it "merges into the active twin, not the skipped copy" do
      result = matched { |item, id, active| [item.merge(fingerprint: id, status: "skipped"), active] }

      expect(result).to eq(all_matched(events: "b" * 64, routines: "b" * 64))
    end

    it "merges into the active twin when the copy was merged into a skipped one" do
      result = matched do |item, id, active|
        [item.merge(fingerprint: id, status: "merged", merged_into: "9" * 64),
         { "title" => "Skipped Root", "fingerprint" => "9" * 64, "status" => "skipped" }, active]
      end

      expect(result).to eq(all_matched(events: "b" * 64, routines: "b" * 64))
    end

    it "still matches a skipped copy that has no active twin" do
      result = matched { |item, id, _| [item.merge(fingerprint: id, status: "skipped")] }

      expect(result).to eq(all_matched(kinds.transform_values { |_, id, _| id }))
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
      result_ab = run_matcher(matcher, events: [incoming],
                                       existing_notices: canonical_candidates(a_fp, b_fp))
      expect(result_ab[:events].first[:fingerprint]).to eq(a_fp)

      result_ba = run_matcher(matcher, events: [incoming],
                                       existing_notices: canonical_candidates(a_fp, b_fp).reverse)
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

    it "merges a reordered title, an ampersand or a shared long quote without calling Decisions" do
      pairs = {
        "reordered" => [{ "title" => "School Band Semester 2 Concert" },
                        { "title" => "Semester 2 School Band Concert" }],
        "ampersand" => [{ "title" => "Band & Choir Night" }, { "title" => "Band and Choir Night" }],
        "shared quote" => [notice_with, { "title" => "Band Evening Recital", "source_quote" => quote }]
      }
      expect(decisions_client).not_to receive(:decide)

      outcomes = pairs.transform_values do |existing, incoming|
        event = { "start_date" => "2026-11-10" }.merge(incoming)
        saved = notice_with("source_quote" => nil).merge(existing)
        result = run_matcher(matcher, events: [event], existing_notices: [saved])
        result[:events].map { |entry| [entry[:action], entry[:fingerprint], entry[:event]["title"]] }
      end

      expect(outcomes).to eq(pairs.transform_values { |_, incoming| [[:merge, "a" * 64, incoming["title"]]] })
    end

    it "leaves these to the AI, which says that each is new" do
      recital = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => quote }
      band = { "title" => "School Band Semester 2 Concert", "source_quote" => nil }
      short = quote_with_tokens(SchoolBell::Dedup::DuplicateMatcherFallback::MIN_QUOTE_TOKENS - 1)
      choir = "Choir members should arrive at the hall by four thirty for warm up exercises"
      at_nine = notice_with("start_time" => "09:00", "year_groups" => ["Year 3"])
      cases = {
        "another date" => [{ "title" => "Semester 2 School Band Concert", "start_date" => "2026-11-12" },
                           notice_with(band)],
        "a skipped event" => [recital, notice_with("status" => "skipped")],
        "a merged event" => [recital, notice_with("status" => "merged", "merged_into" => "c" * 64)],
        "other years" => [recital.merge("year_groups" => ["Year 5"]), at_nine],
        "another time" => [recital.merge("year_groups" => ["Year 3"], "start_time" => "10:00"), at_nine],
        "a short quote" => [recital.merge("source_quote" => short), notice_with("source_quote" => short)],
        "two claimants" => [recital, notice_with, notice_with("title" => "Evening Concert", "fingerprint" => "b" * 64)],
        "two mentions" => [recital.except("source_quote").merge("mentions" => [{ "quote" => quote },
                                                                               { "quote" => choir }]),
                           notice_with,
                           notice_with("title" => "Choir Evening", "source_quote" => choir, "fingerprint" => "b" * 64)],
        "a one-word title" => [{ "title" => "Mass", "start_date" => "2026-11-10" },
                               notice_with("title" => "School Mass", "source_quote" => nil)]
      }
      allow(decisions_client).to receive(:decide)
        .and_return("e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("new_item", 0.9))

      outcomes = cases.transform_values do |incoming, *existing|
        run_matcher(matcher, events: [incoming], existing_notices: existing)[:events].map { |entry| entry[:action] }
      end

      expect(outcomes).to eq(cases.transform_values { [:new] })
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
      result = run_matcher(matcher, events: [incoming], existing_notices: existing_notices)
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
      result = run_matcher(matcher, events: [incoming], existing_notices: existing_notices)
      expect(result[:events].first[:fingerprint]).to eq(kept_fp)
      expect(result[:events].first[:action]).to eq(:merge)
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

      result = run_matcher(fallback_matcher, routines: [incoming],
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

      result = run_matcher(fallback_matcher, routines: [incoming],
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
      result = run_matcher(matcher, routines: [incoming],
                                    existing_routines: existing_routines)

      expect(result[:routines].first[:action]).to eq(:new)
      expect(result[:routines].first[:fingerprint]).to eq(described_class.routine_fingerprint(incoming))
    end
  end
end
