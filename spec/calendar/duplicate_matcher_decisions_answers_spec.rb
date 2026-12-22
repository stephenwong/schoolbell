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

  describe "relevance and match bands" do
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

    it "auto-drops an event matched to an existing routine with probability >= 0.75" do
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

    it "marks an event matched to an existing event with 0.45 <= prob < 0.75 as possible_duplicate" do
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

    it "auto-merges an event duplicate at exactly 0.75 and flags at 0.74" do
      existing_fp = "e" * 64
      existing_notices = [{ "title" => "Swimming Carnival", "start_date" => "2026-11-10",
                            "fingerprint" => existing_fp }]

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "n0", "confidence" => 0.75 }
      )
      merged = matcher.match_all(
        events: [{ "title" => "Swim Day", "start_date" => "2026-11-10" }], routines: [],
        existing_notices: existing_notices, existing_routines: []
      )
      expect(merged[:events].first[:action]).to eq(:merge)
      expect(merged[:events].first[:fingerprint]).to eq(existing_fp)

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "n0", "confidence" => 0.74 }
      )
      flagged = matcher.match_all(
        events: [{ "title" => "Swim Day", "start_date" => "2026-11-10" }], routines: [],
        existing_notices: existing_notices, existing_routines: []
      )
      expect(flagged[:events].first[:action]).to eq(:possible_duplicate)
    end

    it "auto-drops a routine overlap at exactly 0.75 and keeps the event as new at 0.74" do
      existing_routines = [{ "title" => "Sports Uniform", "days_of_week" => ["TU"], "fingerprint" => "d" * 64 }]
      event = { "title" => "Year 3 Sports Uniform Reminder", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.90 }, "e0_dup" => { "choice" => "x0", "confidence" => 0.75 }
      )
      dropped = matcher.match_all(events: [event], routines: [], existing_notices: [],
                                  existing_routines: existing_routines)
      expect(dropped[:events]).to eq([])
      expect(dropped[:dropped].first[:reason]).to eq("routine_overlap")
      expect(dropped[:dropped].first[:score]).to eq(0.75)

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.90 }, "e0_dup" => { "choice" => "x0", "confidence" => 0.74 }
      )
      kept = matcher.match_all(events: [event], routines: [], existing_notices: [],
                               existing_routines: existing_routines)
      expect(kept[:dropped]).to eq([])
      expect(kept[:events].first[:action]).to eq(:new)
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

      captured = capture_decide(
        decisions_client,
        {
          "e0_rel" => { "noul" => 0.95 }, "e0_act" => { "noul" => 0.20 },
          "e1_rel" => { "noul" => 0.95 }, "e1_act" => { "noul" => 0.20 },
          "e2_rel" => { "noul" => 0.95 }, "e2_act" => { "noul" => 0.90 }
        }
      )

      result = matcher.match_all(
        events: [soft_event, deadline_event, real_event],
        routines: [],
        existing_notices: [],
        existing_routines: []
      )

      captured_questions = captured[:questions]
      expect(captured_questions).to have_key("e0_act")
      expect(result[:events][0][:event]["action_required"]).to be_nil
      expect(result[:events][1][:event]["action_required"]).to eq("Bring lunch")
      expect(result[:events][2][:event]["action_required"]).to eq("Return permission slip")
    end

    it "tags empty year_groups as Whole School when e0_all >= 0.75 and flags needs_review when < 0.35" do
      whole_school_event = base_event.merge("year_groups" => [])
      missing_yg_event = base_event.merge("title" => "Year Camp", "year_groups" => [])
      known_yg_event = base_event.merge("title" => "Music Night", "year_groups" => ["Year 4"])

      captured = capture_decide(
        decisions_client,
        {
          "e0_rel" => { "noul" => 0.95 }, "e0_all" => { "noul" => 0.88 },
          "e1_rel" => { "noul" => 0.95 }, "e1_all" => { "noul" => 0.20 },
          "e2_rel" => { "noul" => 0.95 }
        }
      )

      result = matcher.match_all(
        events: [whole_school_event, missing_yg_event, known_yg_event],
        routines: [],
        existing_notices: [],
        existing_routines: []
      )

      captured_questions = captured[:questions]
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

  describe "probability aggregation" do
    let(:existing_notices) do
      [
        { "title" => "Swimming Carnival Copy 1", "start_date" => "2026-11-10", "fingerprint" => "1" * 64 },
        { "title" => "Swimming Carnival Copy 2", "start_date" => "2026-11-10", "fingerprint" => "2" * 64 },
        { "title" => "Swimming Carnival Copy 3", "start_date" => "2026-11-10", "fingerprint" => "3" * 64 }
      ]
    end
    let(:incoming) { { "title" => "Swim Day", "start_date" => "2026-11-10" } }

    it "flags split mass as possible_duplicate using aggregate, without merging on the argmax individual" do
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

      entry = result[:events].first
      expect(entry[:action]).to eq(:possible_duplicate)
      expect(entry[:fingerprint]).to eq(SchoolBell::Calendar::Deduper.fingerprint(incoming))
      expect(entry[:event]["possible_duplicate_of"]).to eq("2" * 64)
      expect(entry[:event]["possible_duplicate_title"]).to eq("Swimming Carnival Copy 2")
    end

    it "merges when the argmax individual probability is at least 0.75" do
      expect(decisions_client).to receive(:decide).once.and_return(
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "probabilities" => { "n0" => 0.80, "n1" => 0.10, "n2" => 0.05, "new_item" => 0.05 } }
        }
      )

      result = matcher.match_all(
        events: [incoming], routines: [], existing_notices: existing_notices, existing_routines: []
      )

      expect(result[:events]).to eq([{ event: incoming, fingerprint: "1" * 64, action: :merge }])
    end

    it "does not drop a routine overlap on aggregate mass when the individual routine probability is below 0.75" do
      existing_routines = [{ "title" => "Sports Uniform", "days_of_week" => ["TU"], "fingerprint" => "d" * 64 }]
      event = { "title" => "Year 3 Sports Uniform Reminder", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        {
          "e0_rel" => { "score" => 0.90 },
          "e0_dup" => { "probabilities" => { "x0" => 0.40, "new_item" => 0.20 } }
        }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: [],
                                 existing_routines: existing_routines)
      expect(result[:dropped]).to eq([])
      expect(result[:events].first[:action]).to eq(:new)
    end
  end

  describe "routine items in Decisions answers" do
    it "keeps a routine as new when the dup answer picks new_item" do
      existing_routines = [{ "title" => "Sports Uniform", "days_of_week" => ["TU"], "fingerprint" => "d" * 64 }]
      incoming = { "title" => "Band Practice", "days_of_week" => ["MO"] }

      expect(decisions_client).to receive(:decide).once.and_return(
        "r0_rel" => { "score" => 0.95 },
        "r0_dup" => { "choice" => "new_item", "confidence" => 0.9 }
      )

      result = matcher.match_all(events: [], routines: [incoming], existing_notices: [],
                                 existing_routines: existing_routines)

      expect(result[:events]).to eq([])
      expect(result[:routines]).to eq([
                                        { routine: incoming,
                                          fingerprint: described_class.routine_fingerprint(incoming), action: :new }
                                      ])
    end

    it "returns nil for a picked id that is not in the shortlist and the candidate for a known id" do
      shortlist = [{ id: "n0", cand: { fingerprint: "a" * 64 } }]

      expect(matcher.send(:find_shortlist_candidate, shortlist, "n0")).to eq({ fingerprint: "a" * 64 })
      expect(matcher.send(:find_shortlist_candidate, shortlist, "n9")).to be_nil
    end
  end

  describe "missing or malformed core Decisions answers (#11, #17)" do
    it "falls back to routine_overlap when Decisions returns {} instead of silently creating a new event" do
      rt_fp = "d" * 64
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10" }
      existing_routines = [{ "title" => "Sports Uniform", "days_of_week" => ["TU"], "fingerprint" => rt_fp }]

      expect(decisions_client).to receive(:decide).once.and_return({})

      result = matcher.match_all(events: [event], routines: [], existing_notices: [],
                                 existing_routines: existing_routines)

      expect(result[:events]).to eq([])
      expect(result[:dropped].first[:reason]).to eq("routine_overlap")
      expect(result[:dropped].first[:matched_fingerprint]).to eq(rt_fp)
    end

    it "falls back to possible_duplicate when _dup is missing but a shortlist was asked" do
      existing_fp = "e" * 64
      existing_notices = [
        { "title" => "Year 3 Book Week Parade", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      event = { "title" => "Book Week Assembly", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return({ "e0_rel" => { "score" => 0.95 } })

      result = matcher.match_all(events: [event], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])

      expect(result[:events].first[:action]).to eq(:possible_duplicate)
      expect(result[:events].first[:event]["possible_duplicate_of"]).to eq(existing_fp)
    end

    it "pre-validates the whole batch before any Decisions mutation" do
      existing_fp = "e" * 64
      existing_notices = [
        { "title" => "Swimming Carnival Gala Extra", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      events = [
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10" },
        { "title" => "Swimming Gala", "start_date" => "2026-11-10" }
      ]

      expect(decisions_client).to receive(:decide).once.and_return(
        {
          "e0_rel" => { "score" => 0.95 },
          "e0_dup" => { "choice" => "n0", "confidence" => 0.90 },
          "e1_dup" => { "choice" => "n0", "confidence" => 0.90 }
        }
      )

      result = matcher.match_all(events: events, routines: [], existing_notices: existing_notices,
                                 existing_routines: [])

      expect(result[:events].map { |entry| entry[:action] }).to eq(%i[possible_duplicate possible_duplicate])
    end

    it "falls back when _dup names an unknown choice id" do
      existing_fp = "e" * 64
      existing_notices = [
        { "title" => "Year 3 Book Week Parade", "start_date" => "2026-11-10", "fingerprint" => existing_fp }
      ]
      event = { "title" => "Book Week Assembly", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "bogus", "confidence" => 0.99 }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])

      expect(result[:events].first[:action]).to eq(:possible_duplicate)
    end

    it "still merges via Decisions when only enrichment answers are omitted" do
      existing_fp = "e" * 64
      existing_notices = [{ "title" => "Swimming Carnival Gala Extra", "start_date" => "2026-11-10",
                            "fingerprint" => existing_fp }]
      event = base_event.merge("action_required" => "Bring bathers")

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "n0", "confidence" => 0.90 }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])

      expect(result[:events].first[:action]).to eq(:merge)
      expect(result[:events].first[:fingerprint]).to eq(existing_fp)
      expect(result[:events].first[:event]["action_required"]).to eq("Bring bathers")
    end

    it "accepts a probabilities-only _dup answer as usable" do
      existing_fp = "e" * 64
      existing_notices = [{ "title" => "Swimming Carnival", "start_date" => "2026-11-10",
                            "fingerprint" => existing_fp }]
      event = { "title" => "Swim Day", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.95 },
        "e0_dup" => { "probabilities" => { "n0" => 0.85, "new_item" => 0.15 } }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])

      expect(result[:events]).to eq([{ event: event, fingerprint: existing_fp, action: :merge }])
    end

    it "falls back when Decisions returns a non-Hash answers payload instead of raising" do
      rt_fp = "d" * 64
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10" }
      existing_routines = [{ "title" => "Sports Uniform", "days_of_week" => ["TU"], "fingerprint" => rt_fp }]

      expect(decisions_client).to receive(:decide).once.and_return([])

      result = matcher.match_all(events: [event], routines: [], existing_notices: [],
                                 existing_routines: existing_routines)

      expect(result[:events]).to eq([])
      expect(result[:dropped].first[:reason]).to eq("routine_overlap")
      expect(result[:dropped].first[:matched_fingerprint]).to eq(rt_fp)
    end

    it "passes validation for an entry that carries no shortlist" do
      entry = { id: "e0", item: { "title" => "Swim Day" } }

      result = matcher.send(:validate_core_answers!, [entry], { "e0_rel" => { "score" => 0.9 } })

      expect(result).to eq([entry])
    end

    it "does not raise on malformed duplicate probabilities and completes via fallback" do
      existing_fp = "e" * 64
      existing_notices = [{ "title" => "Swimming Carnival", "start_date" => "2026-11-10",
                            "fingerprint" => existing_fp }]
      event = { "title" => "Swim Day", "start_date" => "2026-11-10" }

      expect(decisions_client).to receive(:decide).once.and_return(
        "e0_rel" => { "score" => 0.95 },
        "e0_dup" => { "probabilities" => { "new_item" => true, "n0" => { "x" => 1 } } }
      )

      result = matcher.match_all(events: [event], routines: [], existing_notices: existing_notices,
                                 existing_routines: [])

      expect(result[:events].first[:action]).to eq(:new)
    end
  end
end
