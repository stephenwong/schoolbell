# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../support/notice_deduplicator_context"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/dedup/notice_deduplicator"

RSpec.describe SchoolBell::Dedup::NoticeDeduplicator do
  include_context "notice deduplicator"

  high_overlap = SchoolBell::Dedup::DedupPolicy::HIGH_OVERLAP
  auto_threshold = SchoolBell::Dedup::DedupPolicy::AUTO_MERGE_THRESHOLD

  describe "#run" do
    it "returns zero counts without calling Decisions API when fewer than 2 items exist" do
      seed_notice("a", title: "Swimming Carnival")
      deduper = build_deduper

      expect(decisions_client).not_to receive(:decide)
      expect(deduper.run).to eq(expected_counts)
    end

    it "keeps approved events over pending duplicates, merges details, and skips the duplicate" do
      approved_fp = seed_notice("a", title: "Zone Swimming Carnival", status: "approved",
                                     sync_status: "synced", cal_event_id: "cal-1", year_groups: ["Year 3"])
      dup_fp = seed_notice("b", title: "Swimming Carnival Zone", location: "Aquatic Centre",
                                start_time: "09:00", year_groups: ["Year 4"])

      stub_decisions_pick(decisions_client, confidence: 0.95) do |input: nil, questions: nil, **|
        expect(questions.keys.size).to eq(1)
        expect(input[:candidates].first[:title]).to eq("Zone Swimming Carnival")
      end

      deduper = build_deduper
      result = deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      kept = repo.get_notice(approved_fp)
      dup = repo.get_notice(dup_fp)
      expect(kept[:status]).to eq("approved")
      expect(kept[:cal_event_id]).to eq("cal-1")
      expect(kept[:location]).to eq("Aquatic Centre")
      expect(kept[:start_time]).to eq("09:00")
      expect(kept[:year_groups]).to contain_exactly("Year 3", "Year 4")
      expect(kept[:details_updated]).to be(true)
      expect(dup[:status]).to eq("merged")
    end

    it "ignores skipped routines as routine-overlap candidates" do
      notice_fp = seed_notice("c", title: "Sport Uniform Day", start_date: "2026-12-21",
                                   year_groups: ["Year 2"])
      upsert_sport_routine("r", status: "skipped")

      deduper = build_deduper(decisions_client: nil, enabled: false)
      expect(deduper.run).to eq(expected_counts)
      expect(repo.get_notice(notice_fp)[:status]).to eq("pending")
    end

    it "treats missing or non-Time created_at as lowest priority in priority_key" do
      deduper = build_deduper(decisions_client: nil, enabled: false)
      nil_key = deduper.send(:priority_key, { status: "pending", created_at: nil, fingerprint: "a" })
      string_key = deduper.send(:priority_key, { status: "pending", created_at: "2026-12-20", fingerprint: "b" })
      time_key = deduper.send(:priority_key,
                              { status: "pending", created_at: Time.utc(2026, 12, 20), fingerprint: "c" })
      expect(nil_key[2]).to eq(Float::INFINITY)
      expect(string_key[2]).to eq(Float::INFINITY)
      expect(time_key[2]).to eq(Time.utc(2026, 12, 20).to_f)

      time_like = Object.new
      time_like.define_singleton_method(:to_time) { Time.utc(2026, 12, 20) }
      to_time_key = deduper.send(:priority_key,
                                 { status: "pending", created_at: time_like, fingerprint: "d" })
      expect(to_time_key[2]).to eq(Time.utc(2026, 12, 20).to_f)
    end

    it "skips merging a restored calendar-linked pending notice as a source without raising" do
      linked_fp = seed_notice("a", title: "Zone Swimming Carnival", status: "approved",
                                   sync_status: "synced", cal_event_id: "cal-1")
      seed_notice("b", title: "Zone Swimming Carnival", status: "approved")
      repo.update_notice_sync(linked_fp, status: "pending")

      deduper = build_deduper(decisions_client: nil, enabled: false, logger: nil)
      result = deduper.run
      expect(result).to eq(expected_counts)
      restored = repo.get_notice(linked_fp)
      expect(restored[:status]).to eq("pending")
      expect(restored[:cal_event_id]).to eq("cal-1")
    end

    it "allows a calendar-linked pending notice to remain the merge target" do
      target_fp = seed_notice("a", title: "Zone Swimming Carnival", location: "Aquatic Centre",
                                   start_time: "09:00", status: "approved", sync_status: "synced",
                                   cal_event_id: "cal-1")
      source_fp = seed_notice("b", title: "Zone Swimming Carnival")
      repo.update_notice_sync(target_fp, status: "pending")

      deduper = build_deduper(decisions_client: nil, enabled: false, logger: nil)
      result = deduper.run
      expect(result[:merged]).to eq(1)
      kept = repo.get_notice(target_fp)
      expect(kept[:status]).to eq("pending")
      expect(kept[:cal_event_id]).to eq("cal-1")
      expect(repo.get_notice(source_fp)[:status]).to eq("merged")
    end

    it "tolerates nil logger when logging a Decisions fallback" do
      seed_notice("a", title: "Cross Country")
      seed_notice("b", title: "Sports Day")
      allow(decisions_client).to receive(:decide)
        .and_raise(SchoolBell::Extraction::DecisionError, "timeout")
      deduper = build_deduper(enabled: true, logger: nil)
      expect { deduper.run }.not_to raise_error
    end

    it "skips pending notices that overlap with existing routines" do
      notice_fp = seed_notice("c", title: "Weekly Sport Uniform", start_date: "2026-12-21",
                                   year_groups: ["Year 2"])
      upsert_sport_routine("r")

      stub_decisions_pick(decisions_client, prefix: "x", confidence: 0.92)

      deduper = build_deduper
      result = deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(notice_fp)[:status]).to eq("skipped")
    end

    it "keeps an event that cancels or changes a routine, whatever the AI says" do
      seed_notice("c", title: "Weekly Sport Uniform Cancelled", start_date: "2026-12-21")
      upsert_sport_routine("r")
      stub_decisions_pick(decisions_client, prefix: "x", confidence: 0.92)

      expect(build_deduper.run).to eq(expected_counts)
      expect(build_deduper(decisions_client: nil, enabled: false).run).to eq(expected_counts)
    end

    it "tells the AI that news about a routine is new" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
      stub_decisions_pick(decisions_client, prefix: "n", confidence: 0.1)
      build_deduper.run

      expect(decisions_client).to have_received(:decide) do |questions:, **|
        expect(questions.values.first[:instructions]).to include("cancels, moves or changes a weekly routine is new")
      end
    end

    it "tells the AI when events start" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala", start_time: "17:00")
      stub_decisions_pick(decisions_client, prefix: "n", confidence: 0.1)
      build_deduper.run

      expect(decisions_client).to have_received(:decide) do |input:, **|
        expect(input[:pending_events].map { |event| event[:start_time] }).to eq(["17:00"])
        expect(input[:candidates].first).not_to have_key(:start_time)
      end
    end

    it "flags a duplicate on another date or at another time, because merging would lose it" do
      seed_notice("a", title: "Swimming Carnival", status: "approved", start_time: "09:00")
      seed_notice("b", title: "Swimming Carnival", start_date: "2026-12-27", start_time: "09:00")
      seed_notice("c", title: "Swimming Carnival for juniors", start_time: "13:00")
      stub_decisions_pick_by_title(decisions_client, title: "Swimming Carnival")

      expect(build_deduper.run).to eq(expected_counts(flagged: 2))
    end

    it "keeps two sessions apart when the event they are compared with has no time" do
      seed_notice("a", title: "Parent Interviews", status: "approved")
      seed_notice("b", title: "Parent Interviews", start_time: "09:00", end_time: "11:00")
      seed_notice("c", title: "Parent Interviews", start_time: "13:00")

      expect(build_deduper(decisions_client: nil, enabled: false).run).to eq(expected_counts(merged: 1, flagged: 1))
      expect(repo.get_notice(fp("a"))).to include(start_time: "09:00", end_time: "11:00")
    end

    it "does not hide an event behind a routine that has ended" do
      upsert_sport_routine("r", title: "Sports Day", days_of_week: %w[SU], year_groups: [], end_date: "2026-09-25")
      seed_notice("a", title: "Sports Day Reminder")
      stub_decisions_pick(decisions_client, prefix: "x")

      expect(build_deduper(decisions_client: nil, enabled: false).run).to eq(expected_counts)
      expect(build_deduper.run).to eq(expected_counts)
    end

    it "flags borderline duplicates (0.45..0.75) without auto-skipping" do
      target_fp = seed_notice("a", title: "Athletics Day", status: "approved")
      maybe_fp = seed_notice("b", title: "School Sports Fun")

      stub_decisions_pick(decisions_client, prefix: "n", confidence: 0.62)

      deduper = build_deduper
      result = deduper.run

      expect(result).to eq(expected_counts(flagged: 1))
      flagged = repo.get_notice(maybe_fp)
      expect(flagged[:status]).to eq("pending")
      expect(flagged[:possible_duplicate_of]).to eq(target_fp)
      expect(flagged[:possible_duplicate_title]).to eq("Athletics Day")
    end

    it "never auto-skips already-approved notices even when two approved notices look identical" do
      seed_notice("a", title: "Book Week Parade", status: "approved")
      seed_notice("b", title: "Book Week Parade 2026", status: "approved")

      deduper = build_deduper
      expect(decisions_client).not_to receive(:decide)
      expect(deduper.run).to eq(expected_counts)
      expect(repo.get_notice(fp("a"))[:status]).to eq("approved")
      expect(repo.get_notice(fp("b"))[:status]).to eq("approved")
    end

    it "merges token-identical duplicates deterministically without calling Decisions API" do
      seed_notice("a", title: "Book Week Parade", status: "approved")
      seed_notice("b", title: "Book Week Parade Reminder")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "handles routine overlap, possible duplicate, distinct event, and disabled mode in fallback" do
      seed_notice("a", title: "Zone Athletics Carnival Gala", status: "approved")
      seed_notice("b", title: "Zone Athletics")
      seed_notice("c", title: "Sport Uniform Day", start_date: "2026-12-21", year_groups: ["Year 2"])
      seed_notice("d", title: "Art Exhibition", start_date: "2026-12-22")
      upsert_sport_routine("r")

      deduper = build_deduper(enabled: false)
      expect(decisions_client).not_to receive(:decide)
      result = deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1, flagged: 1))
      expect(repo.get_notice(fp("c"))[:status]).to eq("skipped")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
      expect(repo.get_notice(fp("d"))[:status]).to eq("pending")
    end

    it "resolves transitive duplicate chains into the highest-priority kept notice" do
      seed_notice("a", title: "Book Week Parade", status: "approved")
      seed_notice("b", title: "Character Dress Up")
      seed_notice("c", title: "Library Celebration", location: "Library")

      expect(decisions_client).to receive(:decide).once do |questions:, **|
        answers = {}
        questions.each do |q_key, q_body|
          crit_keys = q_body[:criteria].keys.reject { |k| k == "new_item" }
          picked = q_key.start_with?("p1") ? crit_keys.first : crit_keys.last
          answers[q_key] = { "choice" => picked, "confidence" => 0.95 }
        end
        answers
      end

      deduper = build_deduper
      result = deduper.run

      expect(result).to eq(expected_counts(merged: 2))
      expect(repo.get_notice(fp("a"))[:location]).to eq("Library")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end

    it "skips Decisions call when pending notices have no in-window candidates" do
      seed_notice("a", title: "Term 1 Welcome", start_date: "2026-02-01")
      seed_notice("b", title: "Term 4 Concert", start_date: "2026-12-01")
      expect(decisions_client).not_to receive(:decide)
      expect(build_deduper.run)
        .to eq(expected_counts)
    end

    it "ignores low-confidence routine picks" do
      seed_notice("c", title: "Concert Rehearsal", start_date: "2026-12-02")
      repo.upsert_routine(fp("r"), { title: "Band Practice", days_of_week: ["TU"], status: "pending" })
      stub_decisions_pick(decisions_client, prefix: "x", confidence: 0.30)
      expect(build_deduper.run)
        .to eq(expected_counts)
    end

    it "handles nil logger and missing dates gracefully in fallback mode" do
      seed_notice("a", title: "School Fair", start_date: nil)
      seed_notice("b", title: "Book Sale", start_date: "")
      deduper = build_deduper(decisions_client: nil, logger: nil)
      expect(deduper.run).to eq(expected_counts)
    end

    it "ignores low-confidence event picks and handles missing created_at timestamps" do
      seed_notice("a", title: "Cross Country")
      seed_notice("b", title: "Music Night")
      stub_decisions_pick(decisions_client, confidence: 0.20)
      expect(build_deduper(logger: nil).run)
        .to eq(expected_counts)
    end

    it "merges token-overlap duplicates at exactly #{high_overlap} deterministically without calling Decisions API" do
      seed_notice("a", title: "Cross Country")
      seed_notice("b", title: "Cross Country Run")
      expect(decisions_client).not_to receive(:decide)
      expect(build_deduper.run)
        .to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "prefers pending notices with more populated fields as the canonical copy" do
      seed_notice("a", title: "School Disco")
      seed_notice("b", title: "School Disco Night", location: "Main Hall", start_time: "18:00", action_required: true)
      stub_decisions_pick(decisions_client, confidence: 0.95) do |input: nil, **|
        expect(input[:candidates].first[:title]).to eq("School Disco Night")
      end
      result = build_deduper.run
      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("a"))[:status]).to eq("merged")
    end

    it "merges exact [start_date, normalized_title] duplicates deterministically without calling Decisions API" do
      seed_notice("a", title: "End of Year Mass – Whole School", start_date: "2026-12-10", status: "approved")
      seed_notice("b", title: "End of Year Mass: Whole School", start_date: "2026-12-10", location: "School Hall")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("a"))[:location]).to eq("School Hall")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "merges reordered-title duplicates deterministically without calling Decisions API" do
      seed_notice("a", title: "School Band Semester 2 Concert", status: "approved")
      seed_notice("b", title: "Semester 2 School Band Concert", location: "Main Hall")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("a"))[:location]).to eq("Main Hall")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "merges identical-quote duplicates deterministically without calling Decisions API" do
      quote = band_concert_quote
      seed_notice("a", title: "Semester 2 Concert", source_quote: quote, status: "approved")
      seed_notice("b", title: "Band Evening Recital", source_quote: quote)

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "never merges away a calendar-linked pending source matching a reordered title variant" do
      seed_notice("a", title: "School Band Semester 2 Concert", status: "approved", sync_status: "synced",
                       cal_event_id: "cal-1")
      seed_notice("b", title: "Semester 2 School Band Concert", cal_event_id: "cal-9")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:cal_event_id]).to eq("cal-9")
    end

    it "never merges into a skipped notice" do
      seed_notice("a", title: "School Band Semester 2 Concert", status: "skipped")
      seed_notice("b", title: "Semester 2 School Band Concert")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
    end

    it "auto-merges Decisions picks at exactly #{auto_threshold}" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")

      stub_decisions_pick(decisions_client, prefix: "n", confidence: SchoolBell::Dedup::DedupPolicy::AUTO_MERGE_THRESHOLD)
      expect(build_deduper.run).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "flags Decisions picks just below #{auto_threshold} instead of auto-merging" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")

      stub_decisions_pick(decisions_client, prefix: "n",
                                            confidence: SchoolBell::Dedup::DedupPolicy::AUTO_MERGE_THRESHOLD - 0.01)
      expect(build_deduper.run).to eq(expected_counts(flagged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
    end

    it "uses individual probabilities for multi-copy clusters: merges a clear pick and flags a split pick" do
      seed_notice("a", title: "Athletics Carnival Copy A", status: "approved")
      seed_notice("b", title: "Athletics Carnival Copy B")
      seed_notice("c", title: "Track and Field Day", location: "Oval")

      allow(decisions_client).to receive(:decide) do |questions:, **|
        answers = {}
        questions.each do |q_key, q_body|
          cands = q_body[:criteria].keys.reject { |k| k == "new_item" }
          probs = cands.to_h { |k| [k, 0.95 / cands.size] }.merge("new_item" => 0.05)
          answers[q_key] = { "choice" => cands.first, "probabilities" => probs }
        end
        answers
      end

      result = build_deduper.run
      expect(result).to eq(expected_counts(merged: 1, flagged: 1))
      expect(repo.get_notice(fp("a"))[:location]).to eq("Oval")
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end

    it "does not exact-merge a canonical duplicate with conflicting time and year groups (#9)" do
      seed_notice("a", title: "Swimming Carnival", start_time: "09:00", year_groups: ["Year 3"], status: "approved")
      seed_notice("b", title: "Swimming Carnival", start_time: "11:00", year_groups: ["Year 5"])

      result = build_deduper(decisions_client: nil, enabled: false).run

      expect(result).to eq(expected_counts(flagged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
    end

    it "keeps the original canonical target when a conflicting duplicate intervenes (#9)" do
      seed_notice("a", title: "Swimming Carnival", start_time: "09:00", year_groups: ["Year 3"], status: "approved")
      seed_notice("b", title: "Swimming Carnival", start_time: "11:00", year_groups: ["Year 5"])
      seed_notice("c", title: "Swimming Carnival", start_time: "09:00", year_groups: ["Year 3"], location: "Pool")

      result = build_deduper(decisions_client: nil, enabled: false).run

      expect(result).to eq(expected_counts(merged: 1, flagged: 1))
      expect(repo.get_notice(fp("a"))[:location]).to eq("Pool")
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end

    it "merges a pending detached notice with a stale calendar id (#88)" do
      seed_notice("a", title: "Zone Swimming Carnival", status: "approved")
      seed_notice("b", title: "Zone Swimming Carnival", cal_event_id: "cal-stale", sync_status: "detached")

      result = build_deduper(decisions_client: nil, enabled: false).run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "falls back when Decisions answers are missing _dup entirely (#11 deduper analogue)" do
      notice_fp = seed_notice("c", title: "Sport Uniform Day", start_date: "2026-12-21",
                                   year_groups: ["Year 2"])
      upsert_sport_routine("r")
      allow(decisions_client).to receive(:decide).and_return({})

      result = build_deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(notice_fp)[:status]).to eq("skipped")
    end

    it "falls back when the _dup choice names a candidate outside the shortlist (#11 deduper analogue)" do
      notice_fp = seed_notice("c", title: "Sport Uniform Day", start_date: "2026-12-21",
                                   year_groups: ["Year 2"])
      upsert_sport_routine("r")
      allow(decisions_client).to receive(:decide) do |questions:, **|
        { questions.keys.first => { "choice" => "bogus", "confidence" => 0.95 } }
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(notice_fp)[:status]).to eq("skipped")
    end

    it "does not flag split Decisions mass via aggregate probability (deduper is individual-only, #12)" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Athletics Gala", status: "approved")
      seed_notice("c", title: "Band Concert", status: "approved")
      seed_notice("d", title: "Track Field Exhibition")

      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        by_title = questions[q_key][:criteria].invert
        probs = { by_title["Athletics Carnival"] => 0.30, by_title["Athletics Gala"] => 0.35,
                  by_title["Band Concert"] => 0.30, "new_item" => 0.05 }
        { q_key => { "choice" => by_title["Athletics Gala"], "probabilities" => probs } }
      end

      result = build_deduper.run

      # Aggregate mass (0.95) may flag in the matcher only; the deduper is
      # individual-only and the argmax individual probability (0.35) is below
      # the flag threshold, so nothing is flagged, merged, or dropped.
      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("d"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("d"))[:possible_duplicate_of].to_s).to eq("")
      expect(repo.get_notice(fp("d"))[:possible_duplicate_title].to_s).to eq("")
    end

    it "does not drop a routine overlap on aggregate mass when the individual routine pick is below threshold (#12)" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("d", title: "Sport Uniform Gala", start_date: "2026-12-21", year_groups: ["Year 2"])
      upsert_sport_routine("r")

      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        by_title = questions[q_key][:criteria].invert
        probs = { by_title["Sport Uniform"] => 0.50, by_title["Athletics Carnival"] => 0.30, "new_item" => 0.20 }
        { q_key => { "choice" => by_title["Sport Uniform"], "probabilities" => probs } }
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("d"))[:status]).to eq("pending")
    end

    it "does not skip a notice approved and calendar-linked while Decisions was in flight (#15)" do
      notice_fp = seed_notice("c", title: "Weekly Sport Uniform", start_date: "2026-12-21",
                                   year_groups: ["Year 2"])
      upsert_sport_routine("r")
      stub_decisions_pick(decisions_client, prefix: "x", confidence: 0.92) do |**|
        repo.update_notice_sync(notice_fp, status: "approved", cal_event_id: "cal-1", sync_status: "synced")
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts)
      kept = repo.get_notice(notice_fp)
      expect(kept[:status]).to eq("approved")
      expect(kept[:cal_event_id]).to eq("cal-1")
    end

    it "does not flag a notice approved and calendar-linked while Decisions was in flight (#15)" do
      seed_notice("a", title: "Athletics Day", status: "approved")
      seed_notice("b", title: "School Sports Fun")
      stub_decisions_pick(decisions_client, prefix: "n", confidence: 0.62) do |**|
        repo.update_notice_sync(fp("b"), status: "approved", cal_event_id: "cal-1", sync_status: "synced")
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts)
      kept = repo.get_notice(fp("b"))
      expect(kept[:status]).to eq("approved")
      expect(kept[:possible_duplicate_of].to_s).to eq("")
    end

    it "continues past an already-merged ArgumentError for one source (#16 caller side, #14)" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
      seed_notice("c", title: "Band Exhibition Gala")
      allow(logger).to receive(:warn)
      stub_decisions_pick_by_title(decisions_client, title: "Athletics Carnival", confidence: 0.95)
      stub_repo_failure(repo, :merge_notice_into, fp("b"),
                        error: ->(src) { ArgumentError.new("Source notice #{src} already merged into another event") })

      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1, incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "dedup_sweep_item_failed", fingerprint: fp("b"), error_class: "ArgumentError"))
    end

    it "continues past a skip failure for one source (#14)" do
      seed_notice("b", title: "Weekly Sport Uniform", start_date: "2026-12-21", year_groups: ["Year 2"])
      seed_notice("c", title: "Sport Uniform Week", start_date: "2026-12-21", year_groups: ["Year 2"])
      upsert_sport_routine("r")
      allow(logger).to receive(:warn)
      stub_decisions_pick_by_title(decisions_client, title: "Sport Uniform", confidence: 0.92)
      stub_repo_failure(repo, :skip_notice_if_pending_unlinked, fp("b"))

      result = build_deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1, incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("c"))[:status]).to eq("skipped")
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "dedup_sweep_item_failed", fingerprint: fp("b"), error_class: "RuntimeError"))
    end

    it "continues past a flag failure for one source (#14)" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
      seed_notice("c", title: "Band Concert Exhibition")
      allow(logger).to receive(:warn)
      stub_decisions_pick_by_title(decisions_client, title: "Athletics Carnival", confidence: 0.62)
      stub_repo_failure(repo, :flag_notice_possible_duplicate_if_pending_unlinked, fp("b"))

      result = build_deduper.run

      expect(result).to eq(expected_counts(flagged: 1, incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of].to_s).to eq("")
      expect(repo.get_notice(fp("c"))[:possible_duplicate_of]).to eq(fp("a"))
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "dedup_sweep_item_failed", fingerprint: fp("b"), error_class: "RuntimeError"))
    end

    it "ranks the shortlist jointly so routines and relevant tail notices survive the shortlist cap (#33)" do
      stub_const("SchoolBell::Dedup::DedupPolicy::SHORTLIST_LIMIT", 9)
      20.times do |i|
        repo.upsert_notice(format("%064x", i + 1), title: "Filler Event Number #{i}",
                                                   start_date: "2026-12-20", status: "approved")
      end
      tail_fp = format("%064x", 999)
      source_fp = format("%064x", 1000)
      repo.upsert_notice(tail_fp, title: "Sport Uniform Extra", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(source_fp, title: "Weekly Sport Uniform", start_date: "2026-12-20",
                                    year_groups: ["Year 2"], status: "pending")
      repo.upsert_routine(format("%064x", 1001), { title: "Sport Uniform", days_of_week: ["MO"],
                                                   year_groups: ["Year 2"], status: "pending" })
      captured = {}
      allow(decisions_client).to receive(:decide) do |questions:, **|
        captured.merge!(questions)
        questions.transform_values { |_| { "choice" => "new_item", "confidence" => 0.9 } }
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(source_fp)[:status]).to eq("pending")
      criteria = captured.values.first[:criteria]
      expect(criteria.size).to eq(10)
      expect(criteria.key("Sport Uniform")).to start_with("x")
      expect(criteria.key("Sport Uniform Extra")).to start_with("n")
    end
  end
end
