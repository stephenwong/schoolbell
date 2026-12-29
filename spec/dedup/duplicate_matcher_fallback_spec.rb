# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/decide_capture_helper"

RSpec.describe SchoolBell::Dedup::DuplicateMatcher do
  include DecideCaptureHelper

  include_context "duplicate matcher fixtures"

  describe "DuplicateMatcherFallback#decide_event" do
    let(:fallback) { SchoolBell::Dedup::DuplicateMatcherFallback.new }
    let(:notice) { { title: "Swimming Carnival", start_date: "2026-11-10", fingerprint: "n" * 64 } }
    let(:routine) do
      { title: "Sports", days_of_week: ["TU"], year_groups: [], fingerprint: "r" * 64 }
    end

    it "decides between merging, flagging, leaving out a routine's reminder and keeping as new" do
      day = { "start_date" => "2026-11-10" }
      carnival = day.merge("title" => "Swimming Carnival")
      plural = day.merge("title" => "Swimming Carnivals")
      quoted = notice.merge(title: "Concert Evening", source_quote: band_concert_quote)
      cases = {
        "same title and date" => [carnival, [notice]],
        "part of the title" => [carnival, [notice.merge(title: "Swimming Carnival Gala Extra")]],
        "a routine's reminder" => [day.merge("title" => "Sports"), [], [routine]],
        "nothing alike" => [day.merge("title" => "Art Show"), []],
        "a shared quote" => [day.merge("title" => "Band Recital", "source_quote" => band_concert_quote), [quoted]],
        "only a stop word differs" => [day.merge("title" => "Mass Year 6"), [notice.merge(title: "Mass for Year 6")]],
        "other years" => [plural.merge("year_groups" => ["Year 5"]), [notice.merge(year_groups: ["Year 3"])]],
        "another time" => [plural.merge("start_time" => "10:00"), [notice.merge(start_time: "09:00")]],
        "a one-word title" => [day.merge("title" => "Mass"), [notice.merge(title: "The Mass")]]
      }

      outcomes = cases.transform_values do |event, notices, routines|
        outcome = fallback.decide_event(event, notices, routines || [])
        [outcome[:action], outcome[:matched_fingerprint], outcome[:score].round(2)]
      end

      saved = "n" * 64
      expect(outcomes).to eq(
        "same title and date" => [:merge, saved, 1.0], "part of the title" => [:possible_duplicate, saved, 0.67],
        "a routine's reminder" => [:routine_overlap, "r" * 64, 1.0], "nothing alike" => [:new, nil, 0.0],
        "a shared quote" => [:merge, saved, 1.0], "only a stop word differs" => [:merge, saved, 1.0],
        "other years" => [:possible_duplicate, saved, 1.0], "another time" => [:possible_duplicate, saved, 1.0],
        "a one-word title" => [:possible_duplicate, saved, 1.0]
      )
    end

    it "matches a string-keyed candidate via FieldLookup title access (#48)" do
      string_notice = { "title" => "Swimming Carnival", "start_date" => "2026-11-10",
                        "fingerprint" => "n" * 64 }

      merge = fallback.decide_event(
        { "title" => "Swimming Carnival", "start_date" => "2026-11-10" }, [string_notice], []
      )
      expect(merge).to eq(action: :merge, matched_fingerprint: "n" * 64, score: 1.0)
    end

    it "compares an event only with routines that run on its date" do
      event = { "title" => "Sports", "start_date" => "2026-11-10" }
      term = ->(from, to) { [routine.merge(start_date: from, end_date: to)] }

      expect(fallback.decide_event(event, [], term.call("2026-10-12", "2026-12-18"))[:action]).to eq(:routine_overlap)
      expect(fallback.decide_event(event, [], term.call("2026-07-21", "2026-09-25"))[:action]).to eq(:new)
      expect(fallback.decide_event(event, [], term.call("2027-02-02", nil))[:action]).to eq(:new)

      # 10 November 2026 is the second Tuesday, in the week from Monday the 9th.
      patterns = [
        { repeats: "fortnightly", fortnight_from: "2026-10-26" },
        { repeats: "fortnightly", fortnight_from: "2026-11-02" },
        { repeats: "fortnightly" }, { repeats: "monthly", month_week: 2 }, { repeats: "monthly", month_week: 1 }
      ].map { |pattern| fallback.decide_event(event, [], [routine.merge(pattern)])[:action] }
      expect(patterns).to eq(%i[routine_overlap new new routine_overlap new])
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

    it "singularizes before rejecting filler words so plural fillers do not survive (#55)" do
      expect(fallback.normalize_title_tokens("Band Concerts Days Reminders")).to eq(%w[band concert])
      expect(fallback.normalize_title_tokens("Schools Annual Uniforms")).to eq([])
    end
  end

  describe "shared fallback within_window?" do
    it "shares the 30-day window boundary and handles invalid or missing dates" do
      fallback = SchoolBell::Dedup::DuplicateMatcherFallback.new
      target = Date.new(2026, 12, 20)

      expect(fallback.within_window?(target, "2026-11-20")).to be(true)
      expect(fallback.within_window?(target, "2026-11-19")).to be(false)
      expect(fallback.within_window?(target, Date.new(2026, 12, 20))).to be(true)
      expect(fallback.within_window?(nil, "2026-12-20")).to be(false)
      expect(fallback.within_window?(target, nil)).to be(false)
      expect(fallback.within_window?(target, "not-a-date")).to be(false)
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
                           existing_notices: existing_notices)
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
                           existing_notices: existing_notices)

      expect(result[:events].size).to eq(1)
      expect(result[:events].first[:action]).to eq(:possible_duplicate)
      expect(result[:events].first[:event]["possible_duplicate_of"]).to eq(existing_fp)
      expect(result[:events].first[:event]["possible_duplicate_title"]).to eq("Year 3 Book Week Parade")
    end

    it "leaves out a reminder of a routine that the same newsletter repeats for a new term" do
      library = { "title" => "Library", "days_of_week" => ["TU"], "year_groups" => ["Year 3"] }
      saved = library.merge("fingerprint" => described_class.routine_fingerprint(library),
                            "start_date" => "2026-07-20", "end_date" => "2026-09-25")
      renewed = library.merge("start_date" => "2026-10-12", "end_date" => "2026-12-17")
      reminders = %w[2026-09-22 2026-10-20 2026-12-22].map do |day|
        { "title" => "Library Day", "start_date" => day, "year_groups" => ["Year 3"] }
      end

      result = run_matcher(fallback_matcher, events: reminders, routines: [renewed], existing_routines: [saved])

      expect(result[:events].map { |entry| entry[:event]["start_date"] }).to eq(["2026-12-22"])
    end

    it "keeps an event for every child beside a routine for one year" do
      library = { "title" => "Library", "days_of_week" => ["TU"], "year_groups" => ["Year 3"],
                  "fingerprint" => "7" * 64 }
      actions = [[], ["Whole School"], ["Year 3"]].to_h do |years|
        event = { "title" => "Library", "start_date" => "2026-11-10", "year_groups" => years }
        [years, run_matcher(fallback_matcher, events: [event], existing_routines: [library])[:events].size]
      end

      expect(actions).to eq([] => 1, ["Whole School"] => 1, ["Year 3"] => 0)
    end

    it "excludes skipped routines from routine-overlap candidates" do
      skipped_rt_fp = "8" * 64
      event = { "title" => "Sports Uniform Reminder", "start_date" => "2026-11-10", "year_groups" => ["Year 3"] }
      existing_routines = [
        { "title" => "Sports Day", "days_of_week" => ["TU"], "year_groups" => ["Year 3"],
          "status" => "skipped", "fingerprint" => skipped_rt_fp }
      ]

      result = run_matcher(fallback_matcher,
                           events: [event], existing_routines: existing_routines)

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
                           routines: [routine],
                           existing_routines: existing_routines)

      expect(result[:routines]).to eq([{ routine: routine, fingerprint: rt_fp, action: :merge }])
    end

    it "keeps unmatched items as :new with canonical fingerprint" do
      result = run_matcher(fallback_matcher,
                           events: [base_event],
                           routines: [base_routine])

      expect(result[:events]).to eq(
        [
          { event: base_event, fingerprint: SchoolBell::Dedup::Deduper.fingerprint(base_event), action: :new }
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
  end
end
