# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/decisions_client"
require_relative "../../lib/calendar/duplicate_matcher"
require_relative "../../lib/security/log_redactor"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/decide_capture_helper"

RSpec.describe SchoolBell::Calendar::DuplicateMatcher do
  include DecideCaptureHelper

  include_context "duplicate matcher fixtures"

  min_quote_tokens = SchoolBell::Calendar::DuplicateMatcherFallback::MIN_QUOTE_TOKENS
  describe "DuplicateMatcherFallback#decide_event" do
    let(:fallback) { SchoolBell::Calendar::DuplicateMatcherFallback.new }
    let(:notice) { { title: "Swimming Carnival", start_date: "2026-11-10", fingerprint: "n" * 64 } }
    let(:routine) do
      { title: "Sports", days_of_week: ["TU"], year_groups: [], fingerprint: "r" * 64 }
    end

    it "returns merge action, matched fingerprint, and score for an exact title/date match" do
      merge = fallback.decide_event(
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10" }, [notice], []
      )
      expect(merge).to eq(action: :merge, matched_fingerprint: "n" * 64, score: 1.0)
    end

    it "matches a string-keyed candidate via FieldLookup title access (#48)" do
      string_notice = { "title" => "Swimming Carnival", "start_date" => "2026-11-10",
                        "fingerprint" => "n" * 64 }

      merge = fallback.decide_event(
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10" }, [string_notice], []
      )
      expect(merge).to eq(action: :merge, matched_fingerprint: "n" * 64, score: 1.0)
    end

    it "returns possible_duplicate for a partial title overlap on the same date" do
      possible = fallback.decide_event(
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10" },
        [notice.merge(title: "Swimming Carnival Gala Extra")], []
      )
      expect(possible[:action]).to eq(:possible_duplicate)
      expect(possible[:matched_fingerprint]).to eq("n" * 64)
      expect(possible[:score]).to be_within(0.01).of(2.0 / 3.0)
    end

    it "returns routine_overlap for an event matching an existing routine" do
      overlap = fallback.decide_event(
        { "title" => "Sports", "start_date" => "2026-11-10" }, [], [routine]
      )
      expect(overlap).to eq(action: :routine_overlap, matched_fingerprint: "r" * 64, score: 1.0)
    end

    it "returns new with a zero score when nothing matches" do
      fresh = fallback.decide_event({ "title" => "Art Show", "start_date" => "2026-11-10" }, [], [])
      expect(fresh).to eq(action: :new, matched_fingerprint: nil, score: 0.0)
    end

    it "returns zero similarity when either token list is empty" do
      expect(fallback.token_similarity([], %w[band])).to eq(0.0)
      expect(fallback.token_similarity(%w[band], [])).to eq(0.0)
      expect(fallback.token_similarity([], [])).to eq(0.0)
    end

    it "collects quotes from Hash mentions only, skipping malformed mention entries" do
      item = {
        "source_quote" => "Main Quote Here",
        "mentions" => ["junk", nil, { "quote" => "Second Quote" }]
      }

      expect(fallback.normalized_quotes(item)).to eq(["main quote here", "second quote"])
    end

    it "records a merge entry when resolve deterministically matches an unmatched event" do
      event = { "title" => "Semester 2 School Band Concert", "start_date" => "2026-11-10" }
      notice = { title: "School Band Semester 2 Concert", start_date: "2026-11-10", fingerprint: "a" * 64 }
      result = { events: [], routines: [], dropped: [] }

      fallback.resolve([event], [], [notice], [], result)

      expect(result[:events]).to eq([{ event: event, fingerprint: "a" * 64, action: :merge }])
      expect(result[:routines]).to eq([])
      expect(result[:dropped]).to eq([])
    end

    it "merges on identical >= #{min_quote_tokens}-token source_quote with score 1.0 under different titles" do
      quote = band_concert_quote
      notice = { title: "Concert Evening", start_date: "2026-11-10", source_quote: quote,
                 fingerprint: "n" * 64 }
      event = { "title" => "Band Recital", "start_date" => "2026-11-10", "source_quote" => quote }

      expect(fallback.decide_event(event, [notice], []))
        .to eq(action: :merge, matched_fingerprint: "n" * 64, score: 1.0)
    end

    it "merges stop-word-only title differences keeping the token score" do
      notice = { title: "Mass for Year 6", start_date: "2026-11-10", fingerprint: "n" * 64 }
      event = { "title" => "Mass Year 6", "start_date" => "2026-11-10" }

      expect(fallback.decide_event(event, [notice], []))
        .to eq(action: :merge, matched_fingerprint: "n" * 64, score: 1.0)
    end

    it "does not merge on disjoint year_groups, flagging possible_duplicate instead" do
      base_notice = { title: "Swimming Carnival", start_date: "2026-11-10", fingerprint: "n" * 64 }

      by_years = fallback.decide_event(
        { "title" => "Swimming Carnivals", "start_date" => "2026-11-10", "year_groups" => ["Year 5"] },
        [base_notice.merge(year_groups: ["Year 3"])], []
      )
      expect(by_years[:action]).to eq(:possible_duplicate)
      expect(by_years[:matched_fingerprint]).to eq("n" * 64)
    end

    it "does not merge on conflicting start_times, flagging possible_duplicate instead" do
      base_notice = { title: "Swimming Carnival", start_date: "2026-11-10", fingerprint: "n" * 64 }

      by_time = fallback.decide_event(
        { "title" => "Swimming Carnivals", "start_date" => "2026-11-10", "start_time" => "10:00" },
        [base_notice.merge(start_time: "09:00")], []
      )
      expect(by_time[:action]).to eq(:possible_duplicate)
    end

    it "singularizes before rejecting filler words so plural fillers do not survive (#55)" do
      expect(fallback.normalize_title_tokens("Band Concerts Days Reminders")).to eq(%w[band concert])
      expect(fallback.normalize_title_tokens("Schools Annual Uniforms")).to eq([])
    end

    it "merges same-date titles differing only by plural filler words in the fallback (#55)" do
      existing_fp = "a" * 64
      existing_notices = [
        { "title" => "Band Concert", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      event = { "title" => "Band Concerts Days Reminders", "start_date" => "2026-11-10" }

      result = run_matcher(fallback_matcher, events: [event], routines: [], existing_notices: existing_notices,
                                             existing_routines: [])

      expect(result[:events].first[:action]).to eq(:merge)
      expect(result[:events].first[:fingerprint]).to eq(existing_fp)
    end

    it "does not merge single-token stop-word variants, flagging possible_duplicate instead" do
      notice = { title: "The Mass", start_date: "2026-11-10", fingerprint: "n" * 64 }
      event = { "title" => "Mass", "start_date" => "2026-11-10" }

      outcome = fallback.decide_event(event, [notice], [])
      expect(outcome[:action]).to eq(:possible_duplicate)
      expect(outcome[:score]).to eq(1.0)
    end
  end

  describe "shared fallback within_window?" do
    it "shares the 30-day window boundary and handles invalid or missing dates" do
      fallback = SchoolBell::Calendar::DuplicateMatcherFallback.new
      target = Date.new(2026, 12, 20)

      expect(fallback.within_window?(target, "2026-11-20")).to be(true)
      expect(fallback.within_window?(target, "2026-11-19")).to be(false)
      expect(fallback.within_window?(target, Date.new(2026, 12, 20))).to be(true)
      expect(fallback.within_window?(nil, "2026-12-20")).to be(false)
      expect(fallback.within_window?(target, nil)).to be(false)
      expect(fallback.within_window?(target, "not-a-date")).to be(false)
    end
  end

  describe ".routine_fingerprint" do
    it "matches Pipeline#routine_fingerprint format" do
      expected = Digest::SHA256.hexdigest("routine:sports uniform day:Year 3,Year 4:TU")
      expect(described_class.routine_fingerprint(base_routine)).to eq(expected)
    end
  end

  describe "Step 4: pure-Ruby fallback" do
    it "merges high-overlap events deterministically without calling Decisions API" do
      existing_fp = "f" * 64
      existing_notices = [
        { "title" => "Annual School Swimming Carnival Day", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      event = { "title" => "Swimming Carnivals", "start_date" => "2026-11-10" }

      expect(decisions_client).not_to receive(:decide)
      result = run_matcher(matcher,
                           events: [event],
                           routines: [],
                           existing_notices: existing_notices,
                           existing_routines: [])
      expect(result[:events]).to eq([{ event: event, fingerprint: existing_fp, action: :merge }])
    end

    it "detects medium-overlap event on same start_date as possible_duplicate" do
      existing_fp = "1" * 64
      existing_notices = [
        { "title" => "Year 3 Book Week Parade", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      event = { "title" => "Book Week Assembly", "start_date" => "2026-11-10" }

      result = run_matcher(fallback_matcher,
                           events: [event],
                           routines: [],
                           existing_notices: existing_notices,
                           existing_routines: [])

      expect(result[:events].size).to eq(1)
      expect(result[:events].first[:action]).to eq(:possible_duplicate)
      expect(result[:events].first[:event]["possible_duplicate_of"]).to eq(existing_fp)
      expect(result[:events].first[:event]["possible_duplicate_title"]).to eq("Year 3 Book Week Parade")
    end

    it "drops event matching existing routine on same weekday and year_groups as routine_overlap" do
      rt_fp = "2" * 64
      # 2026-11-10 is a Tuesday (TU)
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10", "year_groups" => ["Year 3"] }
      existing_routines = [
        { "title" => "Sports Day", "days_of_week" => ["TU"],
          "year_groups" => ["Year 3", "Year 4"], "fingerprint" => rt_fp }
      ]

      result = run_matcher(fallback_matcher,
                           events: [event],
                           routines: [],
                           existing_notices: [],
                           existing_routines: existing_routines)

      expect(result[:events]).to eq([])
      expect(result[:dropped].first[:reason]).to eq("routine_overlap")
      expect(result[:dropped].first[:matched_fingerprint]).to eq(rt_fp)
    end

    it "excludes skipped routines from routine-overlap candidates" do
      skipped_rt_fp = "8" * 64
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10", "year_groups" => ["Year 3"] }
      existing_routines = [
        { "title" => "Sports Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"],
          "status" => "skipped", "fingerprint" => skipped_rt_fp }
      ]

      result = run_matcher(fallback_matcher,
                           events: [event], routines: [], existing_notices: [], existing_routines: existing_routines)

      expect(result[:dropped]).to eq([])
      expect(result[:events].first[:action]).to eq(:new)
    end

    it "merges routine matching existing routine on same weekday and year_groups" do
      rt_fp = "3" * 64
      routine = { "title" => "Library Bags", "days_of_week" => ["WE"], "year_groups" => ["Year 2"] }
      existing_routines = [
        { "title" => "Library Bag Reminder", "days_of_week" => ["WE"],
          "year_groups" => ["Year 2"], "fingerprint" => rt_fp }
      ]

      result = run_matcher(fallback_matcher,
                           events: [],
                           routines: [routine],
                           existing_notices: [],
                           existing_routines: existing_routines)

      expect(result[:routines]).to eq([{ routine: routine, fingerprint: rt_fp, action: :merge }])
    end

    it "keeps unmatched items as :new with canonical fingerprint" do
      result = run_matcher(fallback_matcher,
                           events: [base_event],
                           routines: [base_routine],
                           existing_notices: [],
                           existing_routines: [])

      expect(result[:events]).to eq(
        [
          { event: base_event, fingerprint: SchoolBell::Calendar::Deduper.fingerprint(base_event), action: :new }
        ]
      )
      expect(result[:routines]).to eq(
        [
          { routine: base_routine, fingerprint: described_class.routine_fingerprint(base_routine), action: :new }
        ]
      )
      expect(result[:dropped]).to eq([])
    end

    it "handles nil/invalid dates and filler-only titles safely in fallback" do
      existing_notices = [
        { "title" => "School Day", "start_date" => "not-a-date", "fingerprint" => "4" * 64 }
      ]
      event = { "title" => "Day", "start_date" => nil, "year_groups" => [] }
      routine = { "title" => "Music", "days_of_week" => ["TH"], "year_groups" => ["Year 5"] }
      existing_routines = [
        { "title" => "Choir", "days_of_week" => ["TH"], "year_groups" => ["Year 5"], "fingerprint" => "5" * 64 }
      ]

      result = run_matcher(fallback_matcher,
                           events: [event],
                           routines: [routine],
                           existing_notices: existing_notices,
                           existing_routines: existing_routines)

      expect(result[:events].first[:action]).to eq(:new)
      expect(result[:routines].first[:action]).to eq(:new)
    end

    it "handles numeric/missing noul scores, unknown choice ids, and new routines from Decisions API" do
      event = { "title" => "Art Show", "start_date" => "not-a-date" }
      existing_notices = [
        { "title" => "Craft Fair", "start_date" => "2026-11-10", "fingerprint" => "6" * 64 }
      ]
      existing_routines = [
        { "title" => "Library", "days_of_week" => ["FR"], "year_groups" => ["K"], "fingerprint" => "7" * 64 }
      ]

      stub_decide(decisions_client,
                  "e0_rel" => 0.9,
                  "e0_dup" => { "choice" => "unknown_id", "confidence" => 0.99 },
                  "r0_rel" => nil,
                  "r0_dup" => "not-a-hash")

      result = run_matcher(matcher,
                           events: [event],
                           routines: [base_routine],
                           existing_notices: existing_notices,
                           existing_routines: existing_routines)

      expect(result[:events].first[:action]).to eq(:new)
      expect(result[:routines].first[:action]).to eq(:new)
    end
  end

  describe "structured logging" do
    let(:logger) { instance_double(SchoolBell::Security::LogRedactor) }
    let(:logged_matcher) { described_class.new(decisions_client: decisions_client, enabled: true, logger: logger) }

    it "logs decisions_match info when Decisions API succeeds" do
      stub_decide(decisions_client, "e0_rel" => score_answer(0.95))
      expect(logger).to receive(:info).with(
        hash_including(
          event: "decisions_match",
          unmatched_events: 1,
          unmatched_routines: 0,
          dropped: 0
        )
      )

      run_matcher(logged_matcher, events: [base_event], routines: [], existing_notices: [], existing_routines: [])
    end

    it "logs decisions_fallback warning with error details when Decisions API fails" do
      allow(decisions_client).to receive(:decide)
        .and_raise(SchoolBell::Extraction::DecisionError, "Decisions API error (HTTP 404, NOT_FOUND)")
      expect(logger).to receive(:warn).with(
        hash_including(
          event: "decisions_fallback",
          error_class: "SchoolBell::Extraction::DecisionError",
          error: "Decisions API error (HTTP 404, NOT_FOUND)",
          unmatched_events: 1,
          unmatched_routines: 0
        )
      )

      result = run_matcher(logged_matcher,
                           events: [base_event], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].size).to eq(1)
    end
  end

  describe "additional deadline edge cases" do
    it "passes a future deadline through to DecisionsClient" do
      timed = described_class.new(decisions_client: decisions_client, enabled: true, clock: -> { 1.0 })
      expect(decisions_client).to receive(:decide).once
                                                  .with(hash_including(deadline: 100.0))
                                                  .and_return("e0_rel" => { "score" => 0.95 },
                                                              "e0_dup" => {
                                                                "choice" => "new_item", "confidence" => 0.9
                                                              })
      result = run_matcher(timed,
                           events: [base_event], routines: [], existing_notices: [], existing_routines: [],
                           deadline: 100.0)
      expect(result[:events].first[:action]).to eq(:new)
    end
  end

  describe "ingestion deadline handling" do
    it "skips the Decisions API and uses Ruby fallback when the deadline has elapsed" do
      timed = described_class.new(decisions_client: decisions_client, enabled: true, clock: -> { 100.0 })
      expect(decisions_client).not_to receive(:decide)

      result = run_matcher(timed,
                           events: [base_event], routines: [],
                           existing_notices: [], existing_routines: [], deadline: 50.0)

      expect(result[:events]).to eq([{ event: base_event, fingerprint: SchoolBell::Calendar::Deduper.fingerprint(base_event),
                                       action: :new }])
    end
  end
end
