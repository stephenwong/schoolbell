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

  describe "Step 1: exact fast path" do
    it "merges exact fingerprint matches for events and routines with 0 API calls" do
      ev_fp = SchoolBell::Calendar::Deduper.fingerprint(base_event)
      rt_fp = described_class.routine_fingerprint(base_routine)

      expect(decisions_client).not_to receive(:decide)

      result = matcher.match_all(
        events: [base_event],
        routines: [base_routine],
        existing_notices: [base_event.merge(fingerprint: ev_fp)],
        existing_routines: [base_routine.merge(fingerprint: rt_fp)]
      )

      expect(result[:events]).to eq([{ event: base_event, fingerprint: ev_fp, action: :merge }])
      expect(result[:routines]).to eq([{ routine: base_routine, fingerprint: rt_fp, action: :merge }])
      expect(result[:dropped]).to eq([])
    end

    it "matches merged notices by exact fingerprint and excludes merged/skipped from Decisions candidates" do
      merged_ev_fp = SchoolBell::Calendar::Deduper.fingerprint(base_event)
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
        { "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 } }
      )

      result = matcher.match_all(
        events: [base_event, new_ev],
        routines: [],
        existing_notices: existing_notices,
        existing_routines: []
      )

      captured_questions = captured[:questions]
      expect(result[:events].first).to eq({ event: base_event, fingerprint: active_ev_fp, action: :merge })
      criteria_titles = captured_questions["e0_dup"][:criteria].values
      expect(criteria_titles).to include("Active Carnival")
      expect(criteria_titles).not_to include("Swimming Carnival")
      expect(criteria_titles).not_to include("Skipped Carnival")
    end
  end

  describe "merged notice exact-match resolution" do
    it "follows merged_into chain to the active root fingerprint" do
      merged_fp = SchoolBell::Calendar::Deduper.fingerprint(base_event)
      mid_fp = "c" * 64
      root_fp = "d" * 64
      existing_notices = [
        base_event.merge(fingerprint: merged_fp, status: "merged", merged_into: mid_fp),
        { "title" => "Mid", "fingerprint" => mid_fp, "status" => "merged", "merged_into" => root_fp },
        { "title" => "Root", "fingerprint" => root_fp, "status" => "pending" }
      ]

      expect(decisions_client).not_to receive(:decide)
      result = matcher.match_all(
        events: [base_event], routines: [],
        existing_notices: existing_notices, existing_routines: []
      )

      expect(result[:events]).to eq([{ event: base_event, fingerprint: root_fp, action: :merge }])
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

      result = matcher.match_all(
        events: [incoming],
        routines: [],
        existing_notices: existing_notices,
        existing_routines: []
      )

      expect(result[:events]).to eq([{ event: incoming, fingerprint: existing_fp, action: :merge }])
    end
  end

  describe "deterministic pre-Decisions matching" do
    let(:quote) { "Join us for the Semester 2 Band Concert on Friday in the hall" }

    def stub_new_item
      allow(decisions_client).to receive(:decide).and_return(
        "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 }
      )
    end

    it "merges reordered titles with token overlap >= 0.8 without calling Decisions" do
      existing_fp = "a" * 64
      existing_notices = [
        { "title" => "School Band Semester 2 Concert", "start_date" => "2026-11-10",
          "fingerprint" => existing_fp, "status" => "pending" }
      ]
      incoming = { "title" => "Semester 2 School Band Concert", "start_date" => "2026-11-10" }

      expect(decisions_client).not_to receive(:decide)
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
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
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:merge)
      expect(result[:events].first[:fingerprint]).to eq(existing_fp)
    end

    it "merges events sharing an identical >= 6-token source_quote under different titles without calling Decisions" do
      existing_fp = "c" * 64
      existing_notices = [
        { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "fingerprint" => existing_fp, "status" => "pending" }
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => quote }

      expect(decisions_client).not_to receive(:decide)
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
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
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(approved_fp)
    end

    it "counts quote claimants only among guard-passing candidates" do
      kept_fp = "a" * 64
      rejected_fp = "b" * 64
      existing_notices = [
        { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "year_groups" => ["Year 5"], "fingerprint" => rejected_fp, "status" => "pending" },
        { "title" => "Evening Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "year_groups" => ["Year 3"], "fingerprint" => kept_fp, "status" => "pending" }
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                   "source_quote" => quote, "year_groups" => ["Year 3"] }

      expect(decisions_client).not_to receive(:decide)
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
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
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "does not deterministically merge into skipped or merged notices sharing the quote" do
      existing_notices = [
        { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "fingerprint" => "a" * 64, "status" => "skipped" },
        { "title" => "Band Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "fingerprint" => "b" * 64, "status" => "merged", "merged_into" => "c" * 64 }
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => quote }

      stub_new_item
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects quote merges on disjoint year_groups or conflicting start_times" do
      existing = { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => quote,
                   "start_time" => "09:00", "year_groups" => ["Year 3"],
                   "fingerprint" => "a" * 64, "status" => "pending" }

      stub_new_item
      by_years = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                   "source_quote" => quote, "year_groups" => ["Year 5"] }
      result = matcher.match_all(events: [by_years], routines: [], existing_notices: [existing],
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)

      stub_new_item
      by_time = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                  "source_quote" => quote, "start_time" => "10:00", "year_groups" => ["Year 3"] }
      result = matcher.match_all(events: [by_time], routines: [], existing_notices: [existing],
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects quotes under 6 tokens and ambiguous multi-claimant quotes" do
      short_quote = "Band Concert Friday Night"
      short_existing = [
        { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => short_quote,
          "fingerprint" => "a" * 64, "status" => "pending" }
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => short_quote }

      stub_new_item
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: short_existing,
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)

      ambiguous_existing = [
        { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "fingerprint" => "a" * 64, "status" => "pending" },
        { "title" => "Evening Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "fingerprint" => "b" * 64, "status" => "pending" }
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10", "source_quote" => quote }

      stub_new_item
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: ambiguous_existing,
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "rejects quote merges when different mentions match different candidates" do
      other_quote = "Choir members should arrive at the hall by four thirty for warm up exercises"
      existing_notices = [
        { "title" => "Semester 2 Concert", "start_date" => "2026-11-10", "source_quote" => quote,
          "fingerprint" => "a" * 64, "status" => "pending" },
        { "title" => "Choir Evening", "start_date" => "2026-11-10", "source_quote" => other_quote,
          "fingerprint" => "b" * 64, "status" => "pending" }
      ]
      incoming = { "title" => "Band Evening Recital", "start_date" => "2026-11-10",
                   "mentions" => [{ "quote" => quote }, { "quote" => other_quote }] }

      stub_new_item
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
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
      result = matcher.match_all(events: [incoming], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])
      expect(result[:events].first[:action]).to eq(:new)
    end
  end

  describe "merged cycle resolution" do
    it "resolves merged cycles and missing merged_into targets safely" do
      fp = SchoolBell::Calendar::Deduper.fingerprint(base_event)
      cycle = [
        base_event.merge(fingerprint: fp, status: "merged", merged_into: "b" * 64),
        base_event.merge(fingerprint: "b" * 64, status: "merged", merged_into: fp)
      ]
      result = matcher.match_all(events: [base_event], routines: [], existing_notices: cycle, existing_routines: [])
      expect(result[:events].first[:fingerprint]).to eq(fp)

      dangling = [base_event.merge(fingerprint: fp, status: "merged", merged_into: "c" * 64)]
      result2 = matcher.match_all(events: [base_event], routines: [],
                                  existing_notices: dangling, existing_routines: [])
      expect(result2[:events].first[:fingerprint]).to eq("c" * 64)
    end
  end
end
