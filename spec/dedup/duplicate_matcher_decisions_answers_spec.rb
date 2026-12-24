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

  drop_threshold = SchoolBell::Dedup::DedupPolicy::DROP_RELEVANCE_THRESHOLD
  auto_threshold = SchoolBell::Dedup::DedupPolicy::AUTO_MERGE_THRESHOLD
  possible_threshold = SchoolBell::Dedup::DedupPolicy::POSSIBLE_DUP_THRESHOLD

  # Parameterized conflict fixtures (#210): only the varied field differs.
  def sports_uniform_routine(fingerprint: "d" * 64)
    { "title" => "Sports Uniform", "days_of_week" => ["TU"], "fingerprint" => fingerprint }
  end

  def notice_with(overrides = {})
    { "title" => "Swimming Carnival", "start_date" => "2026-11-10", "fingerprint" => "e" * 64 }.merge(overrides)
  end

  describe "an event the AI matches to a saved one on other dates" do
    def match(event, saved)
      stub_decide(decisions_client, "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("n0", 0.92))
      run_matcher(matcher, events: [event], existing_notices: [notice_with(saved)])[:events].first
    end

    it "is kept as a possible duplicate, so a new date is never thrown away" do
      moved = { "title" => "Swimming Carnival", "start_date" => "2026-11-17" }

      expect(match(moved, {})).to include(action: :possible_duplicate,
                                          fingerprint: SchoolBell::Dedup::Deduper.fingerprint(moved))
    end

    it "is kept as a possible duplicate when it moved to an earlier day, or to a later start in a longer event" do
      camp = { "end_date" => "2026-11-12" }
      earlier = { "title" => "Swimming Carnival", "start_date" => "2026-11-09" }
      starts_later = { "title" => "Swimming Carnival", "start_date" => "2026-11-11", "end_date" => "2026-11-12" }

      expect([match(earlier, {}), match(earlier, camp), match(starts_later, camp)].map { |entry| entry[:action] })
        .to all(eq(:possible_duplicate))
    end

    it "is kept as a possible duplicate when it says the event is cancelled, with or without the AI" do
      news = { "title" => "Swimming Carnival Cancelled", "start_date" => "2026-11-10" }

      expect(match(news, {})).to include(action: :possible_duplicate)
      result = run_matcher(fallback_matcher, events: [news], existing_notices: [notice_with])
      expect(result[:events].first).to include(action: :possible_duplicate)
    end

    it "is merged when it names a day within a longer event" do
      day = { "title" => "Book Fair opens for parents", "start_date" => "2026-11-11" }

      expect(match(day, "title" => "Book Fair", "end_date" => "2026-11-13"))
        .to include(action: :merge, fingerprint: "e" * 64)
    end
  end

  it "keeps the second of two sessions that the AI matches to one saved event" do
    sessions = [%w[1 09:00], %w[5 13:00]].map do |year, time|
      { "title" => "Interviews for Year #{year} parents", "start_date" => "2026-11-10", "start_time" => time }
    end
    pick = choice_answer("n0", 0.92)
    stub_decide(decisions_client, "e0_rel" => score_answer(0.95), "e0_dup" => pick,
                                  "e1_rel" => score_answer(0.95), "e1_dup" => pick)

    result = run_matcher(matcher, events: sessions, existing_notices: [notice_with("title" => "Parent Interviews")])

    expect(result[:events].map { |entry| entry[:action] }).to eq(%i[merge possible_duplicate])
  end

  describe "relevance and match bands" do
    it "auto-drops items with relevance score < #{drop_threshold}" do
      ad_event = { "title" => "Local Plumber 10% Off", "start_date" => "2026-11-10" }

      stub_decide(decisions_client, "e0_rel" => score_answer(0.12))

      result = run_matcher(matcher, events: [ad_event], routines: [], existing_notices: [], existing_routines: [])

      expect(result[:events]).to eq([])
      expect(result[:dropped]).to eq(
        [
          { kind: "event", title: "Local Plumber 10% Off", reason: "low_relevance",
            score: 0.12, matched_fingerprint: nil }
        ]
      )
    end

    it "auto-drops an event matched to an existing routine with probability >= #{auto_threshold}" do
      rt_fp = "d" * 64
      event = { "title" => "Year 3 Sports Uniform Reminder", "start_date" => "2026-11-10" }
      existing_routines = [sports_uniform_routine(fingerprint: rt_fp)]

      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.90), "e0_dup" => choice_answer("x0", 0.91))

      result = run_matcher(matcher,
                           events: [event],
                           routines: [],
                           existing_notices: [],
                           existing_routines: existing_routines)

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

    it "marks an event with #{possible_threshold} <= prob < #{auto_threshold} as possible_duplicate" do
      existing_fp = "e" * 64
      event = { "title" => "Swim Day", "start_date" => "2026-11-10" }
      existing_notices = [notice_with("fingerprint" => existing_fp)]

      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("n0", 0.62))

      result = run_matcher(matcher,
                           events: [event],
                           routines: [],
                           existing_notices: existing_notices,
                           existing_routines: [])

      expect(result[:events].size).to eq(1)
      entry = result[:events].first
      expect(entry[:action]).to eq(:possible_duplicate)
      expect(entry[:fingerprint]).to eq(SchoolBell::Dedup::Deduper.fingerprint(event))
      expect(entry[:event]["possible_duplicate_of"]).to eq(existing_fp)
      expect(entry[:event]["possible_duplicate_title"]).to eq("Swimming Carnival")
    end
  end

  describe "the AI's score limits" do
    def outcome(answers, event: { "title" => "Swim Day", "start_date" => "2026-11-10" }, **saved)
      allow(decisions_client).to receive(:decide).and_return(answers)
      run_matcher(matcher, events: [event], **saved)
    end

    it "drops an event below 0.35 relevance, and marks one below 0.70 for review" do
      outcomes = [0.34, 0.35, 0.69, 0.70].to_h do |score|
        entry = outcome({ "e0_rel" => score_answer(score) })[:events].first
        [score, entry ? entry[:event].fetch("needs_review", false) : :dropped]
      end

      expect(outcomes).to eq(0.34 => :dropped, 0.35 => true, 0.69 => true, 0.70 => false)
    end

    it "merges a duplicate of an event from 0.75, and flags one from 0.45" do
      outcomes = [0.75, 0.74, 0.45, 0.44].to_h do |sure|
        answers = { "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("n0", sure) }
        [sure, outcome(answers, existing_notices: [notice_with])[:events].first[:action]]
      end

      expect(outcomes).to eq(0.75 => :merge, 0.74 => :possible_duplicate, 0.45 => :possible_duplicate, 0.44 => :new)
    end

    it "leaves out a routine's reminder from 0.75" do
      outcomes = [0.75, 0.74].to_h do |sure|
        answers = { "e0_rel" => score_answer(0.90), "e0_dup" => choice_answer("x0", sure) }
        result = outcome(answers, event: { "title" => "Year 3 Sports Uniform Reminder", "start_date" => "2026-11-10" },
                                  existing_routines: [sports_uniform_routine])
        [sure, [result[:events].map { |entry| entry[:action] }, result[:dropped].map { |entry| entry[:score] }]]
      end

      expect(outcomes).to eq(0.75 => [[], [0.75]], 0.74 => [[:new], []])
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

      result = run_matcher(matcher,
                           events: [soft_event, deadline_event, real_event],
                           routines: [],
                           existing_notices: [],
                           existing_routines: [])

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
          "e0_rel" => score_answer(0.95), "e0_all" => score_answer(0.88),
          "e1_rel" => score_answer(0.95), "e1_all" => score_answer(0.20),
          "e2_rel" => score_answer(0.95)
        }
      )

      result = run_matcher(matcher,
                           events: [whole_school_event, missing_yg_event, known_yg_event],
                           routines: [],
                           existing_notices: [],
                           existing_routines: [])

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
      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95), "e0_rtn" => score_answer(0.88))

      result = run_matcher(matcher, events: [event], routines: [], existing_notices: [], existing_routines: [])
      expect(result[:events].first[:event]["likely_routine"]).to be(true)
      expect(result[:events].first[:event]["needs_review"]).to be(true)
    end

    it "sets allowlisted category when e0_cat confidence >= 0.65 and ignores invalid or low-confidence values" do
      good_event = base_event.merge("title" => "Walkathon")
      bad_cat_event = base_event.merge("title" => "Mystery Event")
      low_conf_event = base_event.merge("title" => "Fun Day")

      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95), "e0_cat" => choice_answer("sport", 0.85),
                  "e1_rel" => score_answer(0.95), "e1_cat" => choice_answer("../evil", 0.99),
                  "e2_rel" => score_answer(0.95), "e2_cat" => choice_answer("community", 0.40))

      result = run_matcher(matcher,
                           events: [good_event, bad_cat_event, low_conf_event],
                           routines: [],
                           existing_notices: [],
                           existing_routines: [])

      expect(result[:events][0][:event]["category"]).to eq("sport")
      expect(result[:events][1][:event]["category"]).to be_nil
      expect(result[:events][2][:event]["category"]).to be_nil
    end
  end

  describe "probability aggregation" do
    let(:existing_notices) do
      [
        notice_with("title" => "Swimming Carnival Copy 1", "fingerprint" => "1" * 64),
        notice_with("title" => "Swimming Carnival Copy 2", "fingerprint" => "2" * 64),
        notice_with("title" => "Swimming Carnival Copy 3", "fingerprint" => "3" * 64)
      ]
    end
    let(:incoming) { { "title" => "Swim Day", "start_date" => "2026-11-10" } }

    it "flags split mass as possible_duplicate using aggregate, without merging on the argmax individual" do
      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95),
                  "e0_dup" => {
                    "choice" => "n0",
                    "probabilities" => { "n0" => 0.30, "n1" => 0.35, "n2" => 0.30, "new_item" => 0.05 }
                  })

      result = run_matcher(matcher,
                           events: [incoming],
                           routines: [],
                           existing_notices: existing_notices,
                           existing_routines: [])

      entry = result[:events].first
      expect(entry[:action]).to eq(:possible_duplicate)
      expect(entry[:fingerprint]).to eq(SchoolBell::Dedup::Deduper.fingerprint(incoming))
      expect(entry[:event]["possible_duplicate_of"]).to eq("2" * 64)
      expect(entry[:event]["possible_duplicate_title"]).to eq("Swimming Carnival Copy 2")
    end

    it "merges when the argmax individual probability is at least 0.75" do
      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95),
                  "e0_dup" => { "probabilities" => { "n0" => 0.80, "n1" => 0.10, "n2" => 0.05, "new_item" => 0.05 } })

      result = run_matcher(matcher,
                           events: [incoming], routines: [], existing_notices: existing_notices, existing_routines: [])

      expect(result[:events]).to eq([{ event: incoming, fingerprint: "1" * 64, action: :merge }])
    end

    it "does not drop a routine overlap on aggregate mass when the individual routine probability is below 0.75" do
      existing_routines = [sports_uniform_routine]
      event = { "title" => "Year 3 Sports Uniform Reminder", "start_date" => "2026-11-10" }

      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.90),
                  "e0_dup" => { "probabilities" => { "x0" => 0.40, "new_item" => 0.20 } })

      result = run_matcher(matcher, events: [event], routines: [], existing_notices: [],
                                    existing_routines: existing_routines)
      expect(result[:dropped]).to eq([])
      expect(result[:events].first[:action]).to eq(:new)
    end
  end

  describe "routine items in Decisions answers" do
    it "keeps a routine as new when the dup answer picks new_item" do
      existing_routines = [sports_uniform_routine]
      incoming = { "title" => "Band Practice", "days_of_week" => ["MO"] }

      stub_decide(decisions_client,
                  "r0_rel" => score_answer(0.95), "r0_dup" => choice_answer("new_item", 0.9))

      result = run_matcher(matcher, events: [], routines: [incoming], existing_notices: [],
                                    existing_routines: existing_routines)

      expect(result[:events]).to eq([])
      expect(result[:routines]).to eq([
                                        { routine: incoming,
                                          fingerprint: described_class.routine_fingerprint(incoming), action: :new }
                                      ])
    end
  end

  describe "missing or malformed core Decisions answers (#11, #17)" do
    it "lets the plain rules take over the whole batch when any answer is unusable" do
      events = [{ "title" => "Book Week Assembly", "start_date" => "2026-11-10" },
                { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10" }]
      parade = { "title" => "Year 3 Book Week Parade", "start_date" => "2026-11-10", "fingerprint" => "e" * 64 }
      # Usable answers that keep both events, so only the plain rules can flag one and leave the other out.
      usable = %w[e0 e1].to_h { |id| ["#{id}_rel", score_answer(0.95)] }
                        .merge("e0_dup" => choice_answer("new_item", 0.9), "e1_dup" => choice_answer("new_item", 0.9))
      bad_answers = {
        "nothing answered" => {},
        "not a hash" => [],
        "a missing answer" => usable.except("e0_dup"),
        "an unknown id" => usable.merge("e1_dup" => choice_answer("bogus", 0.99)),
        "malformed probabilities" => usable.merge("e0_dup" => { "probabilities" => { "new_item" => true } }),
        "a failed request" => SchoolBell::Extraction::DecisionError,
        "no quota left" => SchoolBell::Ingestion::QuotaError
      }

      outcomes = bad_answers.transform_values do |answer|
        stub = allow(decisions_client).to receive(:decide)
        answer.is_a?(Class) ? stub.and_raise(answer, "no answer") : stub.and_return(answer)
        result = run_matcher(matcher, events: events, existing_notices: [parade],
                                      existing_routines: [sports_uniform_routine])
        [result[:events].map { |entry| [entry[:action], entry[:event]["possible_duplicate_of"]] },
         result[:dropped].map { |entry| entry.values_at(:reason, :matched_fingerprint) }]
      end

      fallback = [[[:possible_duplicate, "e" * 64]], [["routine_overlap", "d" * 64]]]
      expect(outcomes).to eq(bad_answers.transform_values { fallback })
    end

    it "pre-validates the whole batch before any Decisions mutation" do
      existing_fp = "e" * 64
      existing_notices = [notice_with("title" => "Swimming Carnival Gala Extra", "fingerprint" => existing_fp)]
      events = [
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10" },
        { "title" => "Swimming Gala", "start_date" => "2026-11-10" }
      ]

      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95),
                  "e0_dup" => choice_answer("n0", 0.90),
                  "e1_dup" => choice_answer("n0", 0.90))

      result = run_matcher(matcher, events: events, routines: [], existing_notices: existing_notices,
                                    existing_routines: [])

      expect(result[:events].map { |entry| entry[:action] }).to eq(%i[possible_duplicate possible_duplicate])
    end

    it "still merges via Decisions when only enrichment answers are omitted" do
      existing_fp = "e" * 64
      existing_notices = [notice_with("title" => "Swimming Carnival Gala Extra", "fingerprint" => existing_fp)]
      event = base_event.merge("action_required" => "Bring bathers")

      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95), "e0_dup" => choice_answer("n0", 0.90))

      result = run_matcher(matcher, events: [event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])

      expect(result[:events].first[:action]).to eq(:merge)
      expect(result[:events].first[:fingerprint]).to eq(existing_fp)
      expect(result[:events].first[:event]["action_required"]).to eq("Bring bathers")
    end

    it "accepts a probabilities-only _dup answer as usable" do
      existing_fp = "e" * 64
      existing_notices = [notice_with("fingerprint" => existing_fp)]
      event = { "title" => "Swim Day", "start_date" => "2026-11-10" }

      stub_decide(decisions_client,
                  "e0_rel" => score_answer(0.95),
                  "e0_dup" => { "probabilities" => { "n0" => 0.85, "new_item" => 0.15 } })

      result = run_matcher(matcher, events: [event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])

      expect(result[:events]).to eq([{ event: event, fingerprint: existing_fp, action: :merge }])
    end

    it "passes validation for an entry that carries no shortlist" do
      # Behavioral equivalent of the deleted validate_core_answers! probe
      # (#207): an event whose only existing notice is far outside the
      # candidate window asks no _dup question, so validation must pass
      # with just the relevance answer and the event stays new.
      event = { "title" => "Swim Day", "start_date" => "2026-11-10" }
      existing_notices = [
        { "title" => "Term 1 Picnic", "start_date" => "2026-02-01", "fingerprint" => "e" * 64 }
      ]

      stub_decide(decisions_client, "e0_rel" => score_answer(0.9))

      result = run_matcher(matcher, events: [event], routines: [], existing_notices: existing_notices,
                                    existing_routines: [])

      expect(result[:events].first[:action]).to eq(:new)
    end
  end
end
