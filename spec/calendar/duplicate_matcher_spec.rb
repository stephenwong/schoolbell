# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../../lib/ingestion/quota_breaker"
require_relative "../../lib/extraction/decisions_client"
require_relative "../../lib/calendar/duplicate_matcher"
require_relative "../../lib/security/log_redactor"

RSpec.describe SchoolBell::Calendar::DuplicateMatcher do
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

  describe ".routine_fingerprint" do
    it "matches Pipeline#routine_fingerprint format" do
      expected = Digest::SHA256.hexdigest("routine:sports uniform day:Year 3,Year 4:TU")
      expect(described_class.routine_fingerprint(base_routine)).to eq(expected)
    end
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

      captured_questions = nil
      expect(decisions_client).to receive(:decide).once do |questions:, **_rest|
        captured_questions = questions
        { "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 } }
      end

      result = matcher.match_all(
        events: [base_event, new_ev],
        routines: [],
        existing_notices: existing_notices,
        existing_routines: []
      )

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

      captured_input = nil
      captured_questions = nil

      expect(decisions_client).to receive(:decide).once do |input:, questions:|
        captured_input = input
        captured_questions = questions
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "choice" => "n0", "confidence" => 0.92 },
          "r0_rel" => { "score" => 0.91 },
          "r0_dup" => { "choice" => "x0", "confidence" => 0.88 }
        }
      end

      result = matcher.match_all(
        events: [new_ev],
        routines: [new_rt],
        existing_notices: existing_notices,
        existing_routines: existing_routines
      )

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

    it "auto-drops items with relevance score < 0.35" do
      ad_event = { "title" => "Local Plumber 10% Off", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        { "e0_rel" => { "score" => 0.12 } }
      )

      result = matcher.match_all(events: [ad_event], routines: [], existing_notices: [], existing_routines: [])

      expect(result[:events]).to eq([])
      expect(result[:dropped]).to eq(
        [
          { kind: "event", title: "Local Plumber 10% Off", reason: "low_relevance",
            score: 0.12, matched_fingerprint: nil }
        ]
      )
    end

    it "flags items with relevance between 0.35 and 0.70 as needs_review" do
      event = { "title" => "Community Market", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        { "e0_rel" => { "score" => 0.55 } }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: [], existing_routines: [])

      expect(result[:events].size).to eq(1)
      expect(result[:events].first[:action]).to eq(:new)
      expect(result[:events].first[:event]["needs_review"]).to be(true)
    end

    it "auto-drops an event matched to an existing routine with probability >= 0.85" do
      rt_fp = "d" * 64
      event = { "title" => "Year 3 Sports Uniform Reminder", "start_date" => "2026-11-10" }
      existing_routines = [{ "title" => "Sports Uniform", "days_of_week" => ["TU"], "fingerprint" => rt_fp }]

      expect(decisions_client).to receive(:decide).once.and_return(
        {
          "e0_rel" => { "score" => 0.90 },
          "e0_dup" => { "choice" => "x0", "confidence" => 0.91 }
        }
      )

      result = matcher.match_all(
        events: [event],
        routines: [],
        existing_notices: [],
        existing_routines: existing_routines
      )

      expect(result[:events]).to eq([])
      expect(result[:dropped]).to eq(
        [
          {
            kind: "event",
            title: "Year 3 Sports Uniform Reminder",
            reason: "routine_overlap",
            score: 0.91,
            matched_fingerprint: rt_fp
          }
        ]
      )
    end

    it "marks an event matched to an existing event with 0.45 <= prob < 0.85 as possible_duplicate" do
      existing_fp = "e" * 64
      event = { "title" => "Swim Day", "start_date" => "2026-11-10" }
      existing_notices = [
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]

      expect(decisions_client).to receive(:decide).once.and_return(
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "choice" => "n0", "confidence" => 0.62 }
        }
      )

      result = matcher.match_all(
        events: [event],
        routines: [],
        existing_notices: existing_notices,
        existing_routines: []
      )

      expect(result[:events].size).to eq(1)
      entry = result[:events].first
      expect(entry[:action]).to eq(:possible_duplicate)
      expect(entry[:fingerprint]).to eq(SchoolBell::Calendar::Deduper.fingerprint(event))
      expect(entry[:event]["possible_duplicate_of"]).to eq(existing_fp)
      expect(entry[:event]["possible_duplicate_title"]).to eq("Swimming Carnival")
    end

    it "caps choice options at MAX_CHOICE_OPTIONS" do
      notices = (0..300).map do |i|
        { "title" => "Event #{i}", "start_date" => "2026-11-10", "fingerprint" => format("%064d", i) }
      end

      captured_questions = nil
      expect(decisions_client).to receive(:decide).once do |questions:, **_rest|
        captured_questions = questions
        { "e0_rel" => { "score" => 0.9 }, "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 } }
      end

      matcher.match_all(events: [base_event], routines: [], existing_notices: notices, existing_routines: [])

      expect(captured_questions["e0_dup"][:criteria].size).to be <= described_class::MAX_CHOICE_OPTIONS
    end
  end

  describe "Step 4: pure-Ruby fallback" do
    let(:fallback_matcher) { described_class.new(decisions_client: nil, enabled: false) }

    it "falls back when enabled is false or when DecisionsClient raises DecisionError or QuotaError" do
      existing_fp = "f" * 64
      existing_notices = [
        { "title" => "Annual School Swimming Carnival Day", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      event = { "title" => "Swimming Carnivals", "start_date" => "2026-11-10" }

      [
        SchoolBell::Extraction::DecisionError.new("timeout"),
        SchoolBell::Ingestion::QuotaExceededError.new("quota exceeded")
      ].each do |err|
        expect(decisions_client).to receive(:decide).once.and_raise(err)
        result = matcher.match_all(
          events: [event],
          routines: [],
          existing_notices: existing_notices,
          existing_routines: []
        )
        expect(result[:events]).to eq([{ event: event, fingerprint: existing_fp, action: :merge }])
      end
    end

    it "detects medium-overlap event on same start_date as possible_duplicate" do
      existing_fp = "1" * 64
      existing_notices = [
        { "title" => "Year 3 Book Week Parade", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      event = { "title" => "Book Week Assembly", "start_date" => "2026-11-10" }

      result = fallback_matcher.match_all(
        events: [event],
        routines: [],
        existing_notices: existing_notices,
        existing_routines: []
      )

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

      result = fallback_matcher.match_all(
        events: [event],
        routines: [],
        existing_notices: [],
        existing_routines: existing_routines
      )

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

      result = fallback_matcher.match_all(
        events: [event], routines: [], existing_notices: [], existing_routines: existing_routines
      )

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

      result = fallback_matcher.match_all(
        events: [],
        routines: [routine],
        existing_notices: [],
        existing_routines: existing_routines
      )

      expect(result[:routines]).to eq([{ routine: routine, fingerprint: rt_fp, action: :merge }])
    end

    it "keeps unmatched items as :new with canonical fingerprint" do
      result = fallback_matcher.match_all(
        events: [base_event],
        routines: [base_routine],
        existing_notices: [],
        existing_routines: []
      )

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

      result = fallback_matcher.match_all(
        events: [event],
        routines: [routine],
        existing_notices: existing_notices,
        existing_routines: existing_routines
      )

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

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => 0.9,
        "e0_dup" => { "choice" => "unknown_id", "confidence" => 0.99 },
        "r0_rel" => nil,
        "r0_dup" => "not-a-hash"
      )

      result = matcher.match_all(
        events: [event],
        routines: [base_routine],
        existing_notices: existing_notices,
        existing_routines: existing_routines
      )

      expect(result[:events].first[:action]).to eq(:new)
      expect(result[:routines].first[:action]).to eq(:new)
    end
  end

  describe "Decision 2 enrichments (items 1 & 3)" do
    it "clears soft action_required when e0_act < 0.50 and no deadline, but preserves genuine action or deadline" do
      soft_event = base_event.merge("action_required" => "Come cheer on your child", "deadline" => nil)
      deadline_event = base_event.merge(
        "title" => "Excursion",
        "action_required" => "Bring lunch",
        "deadline" => "2026-11-05"
      )
      real_event = base_event.merge("title" => "Camp", "action_required" => "Return permission slip")

      captured_questions = nil
      expect(decisions_client).to receive(:decide).once do |questions:, **_rest|
        captured_questions = questions
        {
          "e0_rel" => { "noul" => 0.95 }, "e0_act" => { "noul" => 0.20 },
          "e1_rel" => { "noul" => 0.95 }, "e1_act" => { "noul" => 0.20 },
          "e2_rel" => { "noul" => 0.95 }, "e2_act" => { "noul" => 0.90 }
        }
      end

      result = matcher.match_all(
        events: [soft_event, deadline_event, real_event],
        routines: [],
        existing_notices: [],
        existing_routines: []
      )

      expect(captured_questions).to have_key("e0_act")
      expect(result[:events][0][:event]["action_required"]).to be_nil
      expect(result[:events][1][:event]["action_required"]).to eq("Bring lunch")
      expect(result[:events][2][:event]["action_required"]).to eq("Return permission slip")
    end

    it "tags empty year_groups as Whole School when e0_all >= 0.75 and flags needs_review when < 0.35" do
      whole_school_event = base_event.merge("year_groups" => [])
      missing_yg_event = base_event.merge("title" => "Year Camp", "year_groups" => [])
      known_yg_event = base_event.merge("title" => "Music Night", "year_groups" => ["Year 4"])

      captured_questions = nil
      expect(decisions_client).to receive(:decide).once do |questions:, **_rest|
        captured_questions = questions
        {
          "e0_rel" => { "noul" => 0.95 }, "e0_all" => { "noul" => 0.88 },
          "e1_rel" => { "noul" => 0.95 }, "e1_all" => { "noul" => 0.20 },
          "e2_rel" => { "noul" => 0.95 }
        }
      end

      result = matcher.match_all(
        events: [whole_school_event, missing_yg_event, known_yg_event],
        routines: [],
        existing_notices: [],
        existing_routines: []
      )

      expect(captured_questions).to have_key("e0_all")
      expect(captured_questions).to have_key("e1_all")
      expect(captured_questions).not_to have_key("e2_all")
      expect(result[:events][0][:event]["year_groups"]).to eq(["Whole School"])
      expect(result[:events][1][:event]["needs_review"]).to be(true)
      expect(result[:events][2][:event]["year_groups"]).to eq(["Year 4"])
    end

    it "flags a new event as likely_routine and needs_review when e0_rtn >= 0.80" do
      event = base_event.merge("title" => "Library every Wednesday")
      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "noul" => 0.95 },
        "e0_rtn" => { "noul" => 0.88 }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].first[:event]["likely_routine"]).to be(true)
      expect(result[:events].first[:event]["needs_review"]).to be(true)
    end

    it "sets allowlisted category when e0_cat confidence >= 0.65 and ignores invalid or low-confidence values" do
      good_event = base_event.merge("title" => "Walkathon")
      bad_cat_event = base_event.merge("title" => "Mystery Event")
      low_conf_event = base_event.merge("title" => "Fun Day")

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "noul" => 0.95 }, "e0_cat" => { "choice" => "sport", "confidence" => 0.85 },
        "e1_rel" => { "noul" => 0.95 }, "e1_cat" => { "choice" => "../evil", "confidence" => 0.99 },
        "e2_rel" => { "noul" => 0.95 }, "e2_cat" => { "choice" => "community", "confidence" => 0.40 }
      )

      result = matcher.match_all(
        events: [good_event, bad_cat_event, low_conf_event],
        routines: [],
        existing_notices: [],
        existing_routines: []
      )

      expect(result[:events][0][:event]["category"]).to eq("sport")
      expect(result[:events][1][:event]["category"]).to be_nil
      expect(result[:events][2][:event]["category"]).to be_nil
    end
  end

  describe "structured logging" do
    let(:logger) { instance_double(SchoolBell::Security::LogRedactor) }
    let(:logged_matcher) { described_class.new(decisions_client: decisions_client, enabled: true, logger: logger) }

    it "logs decisions_match info when Decisions API succeeds" do
      allow(decisions_client).to receive(:decide).and_return({ "e0_rel" => { "score" => 0.95 } })
      expect(logger).to receive(:info).with(
        hash_including(
          event: "decisions_match",
          unmatched_events: 1,
          unmatched_routines: 0,
          dropped: 0
        )
      )

      logged_matcher.match_all(events: [base_event], routines: [], existing_notices: [], existing_routines: [])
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

      result = logged_matcher.match_all(
        events: [base_event], routines: [], existing_notices: [], existing_routines: []
      )
      expect(result[:events].size).to eq(1)
    end
  end

  describe "intra-batch consolidation" do
    it "collapses duplicate events within the same newsletter before matching against Firestore" do
      table_ev = {
        "title" => "End of Year Mass – Whole School",
        "start_date" => "2026-12-10",
        "start_time" => nil,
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

      expect(decisions_client).to receive(:decide).once.and_return(
        { "e0_rel" => { "score" => 0.95 } }
      )

      result = matcher.match_all(
        events: [table_ev, body_ev],
        routines: [],
        existing_notices: [],
        existing_routines: []
      )

      expect(result[:events].size).to eq(1)
      merged = result[:events].first[:event]
      expect(merged["start_time"]).to eq("09:30")
      expect(merged["end_time"]).to eq("10:30")
      expect(merged["location"]).to eq("School Hall")
      expect(merged["year_groups"]).to contain_exactly("Year 3", "Whole School")
      expect(merged["source_quote"]).to include("Thursday 10 December")
      expect(merged["mentions"].size).to eq(2)
    end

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

    it "aggregates 1 - probs['new_item'] to prevent probability splitting across multiple duplicates" do
      existing_notices = [
        { "title" => "Swimming Carnival Copy 1", "start_date" => "2026-11-10", "fingerprint" => "1" * 64 },
        { "title" => "Swimming Carnival Copy 2", "start_date" => "2026-11-10", "fingerprint" => "2" * 64 },
        { "title" => "Swimming Carnival Copy 3", "start_date" => "2026-11-10", "fingerprint" => "3" * 64 }
      ]
      incoming = { "title" => "Swim Day", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => {
            "choice" => "n0",
            "probabilities" => { "n0" => 0.30, "n1" => 0.35, "n2" => 0.30, "new_item" => 0.05 }
          }
        }
      )

      result = matcher.match_all(
        events: [incoming],
        routines: [],
        existing_notices: existing_notices,
        existing_routines: []
      )

      expect(result[:events]).to eq([{ event: incoming, fingerprint: "2" * 64, action: :merge }])
    end
  end

  describe "intra-batch end_date merge" do
    it "adopts a later end_date from a second mention when first lacks one" do
      first = {
        "title" => "School Camp", "start_date" => "2026-12-10", "end_date" => nil,
        "source_quote" => "School Camp 10 December", "year_groups" => ["Year 3"]
      }
      second = first.merge("end_date" => "2026-12-12", "source_quote" => "Camp runs 10 to 12 December")
      expect(decisions_client).to receive(:decide).once.and_return({ "e0_rel" => { "score" => 0.95 } })

      result = matcher.match_all(events: [first, second], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].first[:event]["end_date"]).to eq("2026-12-12")
    end

    it "ignores an earlier incoming end_date than start_date" do
      first = {
        "title" => "School Camp", "start_date" => "2026-12-10", "end_date" => nil,
        "source_quote" => "School Camp 10 December", "year_groups" => ["Year 3"]
      }
      second = first.merge("end_date" => "2026-12-09", "source_quote" => "Camp runs 9 to 10 December")
      expect(decisions_client).to receive(:decide).once.and_return({ "e0_rel" => { "score" => 0.95 } })

      result = matcher.match_all(events: [first, second], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].first[:event]["end_date"]).to be_nil
    end
  end

  describe "additional merge and deadline edge cases" do
    it "handles intra-batch events without year_groups, with existing end_date, and shorter/no quotes" do
      first = {
        "title" => "School Camp", "start_date" => "2026-12-10", "end_date" => "2026-12-12",
        "source_quote" => "Longer camp quote here", "year_groups" => []
      }
      second = { "title" => "School Camp", "start_date" => "2026-12-10", "source_quote" => "Short" }
      no_quote_a = { "title" => "Library Day", "start_date" => "2026-12-11", "year_groups" => [] }
      no_quote_b = { "title" => "Library Day", "start_date" => "2026-12-11", "year_groups" => [] }
      allow(decisions_client).to receive(:decide).and_return(
        "e0_rel" => { "score" => 0.95 }, "e1_rel" => { "score" => 0.95 },
        "e2_rel" => { "score" => 0.95 }
      )

      result = matcher.match_all(
        events: [first, second, no_quote_a, no_quote_b], routines: [],
        existing_notices: [], existing_routines: []
      )
      camp = result[:events].find { |entry| entry[:event]["title"] == "School Camp" }[:event]
      expect(camp["end_date"]).to eq("2026-12-12")
      expect(camp["source_quote"]).to eq("Longer camp quote here")
      expect(camp["year_groups"]).to eq([])
      expect(result[:events].size).to eq(2)
    end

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

    it "passes a future deadline through to DecisionsClient" do
      timed = described_class.new(decisions_client: decisions_client, enabled: true, clock: -> { 1.0 })
      expect(decisions_client).to receive(:decide).once
                                                  .with(hash_including(deadline: 100.0))
                                                  .and_return("e0_rel" => { "score" => 0.95 },
                                                              "e0_dup" => {
                                                                "choice" => "new_item", "confidence" => 0.9
                                                              })
      result = timed.match_all(
        events: [base_event], routines: [], existing_notices: [], existing_routines: [], deadline: 100.0
      )
      expect(result[:events].first[:action]).to eq(:new)
    end
  end

  describe "ingestion deadline handling" do
    it "skips the Decisions API and uses Ruby fallback when the deadline has elapsed" do
      timed = described_class.new(decisions_client: decisions_client, enabled: true, clock: -> { 100.0 })
      expect(decisions_client).not_to receive(:decide)

      result = timed.match_all(
        events: [base_event], routines: [],
        existing_notices: [], existing_routines: [], deadline: 50.0
      )

      expect(result[:events]).to eq([{ event: base_event, fingerprint: SchoolBell::Calendar::Deduper.fingerprint(base_event),
                                       action: :new }])
    end
  end
end
