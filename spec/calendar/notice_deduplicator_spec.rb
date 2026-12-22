# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/calendar/notice_deduplicator"

RSpec.describe SchoolBell::Calendar::NoticeDeduplicator do
  let(:firestore) { FakeFirestore::Client.new({}) }
  let(:repo) { SchoolBell::Store::FirestoreRepo.new(client: firestore, prefix: "test_") }
  let(:logger) { instance_double(SchoolBell::Security::LogRedactor, info: nil, warn: nil) }
  let(:decisions_client) { instance_double(SchoolBell::Extraction::DecisionsClient) }

  def fp(char)
    char * 64
  end

  def build_deduper(**overrides)
    defaults = { repo: repo, decisions_client: decisions_client, logger: logger }
    described_class.new(**defaults, **overrides)
  end

  def expected_counts(merged: 0, routine_overlaps: 0, flagged: 0)
    { merged: merged, routine_overlaps: routine_overlaps, flagged: flagged }
  end

  describe "#run" do
    it "returns zero counts without calling Decisions API when fewer than 2 items exist" do
      repo.upsert_notice(fp("a"), title: "Swimming Carnival", start_date: "2026-12-20", status: "pending")
      deduper = build_deduper

      expect(decisions_client).not_to receive(:decide)
      expect(deduper.run).to eq(expected_counts)
    end

    it "keeps approved events over pending duplicates, merges details, and skips the duplicate" do
      approved_fp = fp("a")
      dup_fp = fp("b")
      repo.upsert_notice(
        approved_fp,
        title: "Zone Swimming Carnival",
        start_date: "2026-12-20",
        status: "approved",
        sync_status: "synced",
        cal_event_id: "cal-1",
        year_groups: ["Year 3"]
      )
      repo.upsert_notice(
        dup_fp,
        title: "Swimming Carnival Zone",
        start_date: "2026-12-20",
        location: "Aquatic Centre",
        start_time: "09:00",
        status: "pending",
        year_groups: ["Year 4"]
      )

      allow(decisions_client).to receive(:decide) do |input:, questions:|
        expect(questions.keys.size).to eq(1)
        q_key = questions.keys.first
        crit = questions[q_key][:criteria]
        target_id = crit.keys.find { |k| k != "new_item" }
        expect(input[:candidates].first[:title]).to eq("Zone Swimming Carnival")
        { q_key => { "choice" => target_id, "confidence" => 0.95 } }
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
      notice_fp = fp("c")
      repo.upsert_notice(
        notice_fp, title: "Weekly Sport Uniform", start_date: "2026-12-21",
                   year_groups: ["Year 2"], status: "pending"
      )
      repo.upsert_routine(
        fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                   year_groups: ["Year 2"], status: "skipped" }
      )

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
      linked_fp = fp("a")
      target_fp = fp("b")
      repo.upsert_notice(linked_fp, title: "Zone Swimming Carnival", start_date: "2026-12-20",
                                    status: "approved", sync_status: "synced", cal_event_id: "cal-1")
      repo.update_notice_sync(linked_fp, status: "pending")
      repo.upsert_notice(target_fp, title: "Zone Swimming Carnival", start_date: "2026-12-20",
                                    status: "approved")

      deduper = build_deduper(decisions_client: nil, enabled: false, logger: nil)
      result = deduper.run
      expect(result).to eq(expected_counts)
      restored = repo.get_notice(linked_fp)
      expect(restored[:status]).to eq("pending")
      expect(restored[:cal_event_id]).to eq("cal-1")
    end

    it "allows a calendar-linked pending notice to remain the merge target" do
      target_fp = fp("a")
      source_fp = fp("b")
      repo.upsert_notice(target_fp, title: "Zone Swimming Carnival", start_date: "2026-12-20",
                                    location: "Aquatic Centre", start_time: "09:00",
                                    status: "approved", sync_status: "synced", cal_event_id: "cal-1")
      repo.update_notice_sync(target_fp, status: "pending")
      repo.upsert_notice(source_fp, title: "Zone Swimming Carnival", start_date: "2026-12-20",
                                    status: "pending")

      deduper = build_deduper(decisions_client: nil, enabled: false, logger: nil)
      result = deduper.run
      expect(result[:merged]).to eq(1)
      kept = repo.get_notice(target_fp)
      expect(kept[:status]).to eq("pending")
      expect(kept[:cal_event_id]).to eq("cal-1")
      expect(repo.get_notice(source_fp)[:status]).to eq("merged")
    end

    it "tolerates nil logger when logging a Decisions fallback" do
      repo.upsert_notice(fp("a"), title: "Cross Country", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("b"), title: "Sports Day", start_date: "2026-12-20", status: "pending")
      allow(decisions_client).to receive(:decide)
        .and_raise(SchoolBell::Extraction::DecisionError, "timeout")
      deduper = build_deduper(enabled: true, logger: nil)
      expect { deduper.run }.not_to raise_error
    end

    it "skips pending notices that overlap with existing routines" do
      notice_fp = fp("c")
      repo.upsert_notice(
        notice_fp,
        title: "Weekly Sport Uniform",
        start_date: "2026-12-21",
        year_groups: ["Year 2"],
        status: "pending"
      )
      repo.upsert_routine(
        fp("r"),
        {
          title: "Sport Uniform",
          days_of_week: ["MO"],
          year_groups: ["Year 2"],
          status: "pending"
        }
      )

      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("x") }
        { q_key => { "choice" => target_id, "confidence" => 0.92 } }
      end

      deduper = build_deduper
      result = deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(notice_fp)[:status]).to eq("skipped")
    end

    it "flags borderline duplicates (0.45..0.75) without auto-skipping" do
      target_fp = fp("a")
      maybe_fp = fp("b")
      repo.upsert_notice(target_fp, title: "Athletics Day", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(maybe_fp, title: "School Sports Fun", start_date: "2026-12-20", status: "pending")

      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("n") }
        { q_key => { "choice" => target_id, "confidence" => 0.62 } }
      end

      deduper = build_deduper
      result = deduper.run

      expect(result).to eq(expected_counts(flagged: 1))
      flagged = repo.get_notice(maybe_fp)
      expect(flagged[:status]).to eq("pending")
      expect(flagged[:possible_duplicate_of]).to eq(target_fp)
      expect(flagged[:possible_duplicate_title]).to eq("Athletics Day")
    end

    it "never auto-skips already-approved notices even when two approved notices look identical" do
      repo.upsert_notice(fp("a"), title: "Book Week Parade", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Book Week Parade 2026", start_date: "2026-12-20", status: "approved")

      deduper = build_deduper
      expect(decisions_client).not_to receive(:decide)
      expect(deduper.run).to eq(expected_counts)
      expect(repo.get_notice(fp("a"))[:status]).to eq("approved")
      expect(repo.get_notice(fp("b"))[:status]).to eq("approved")
    end

    it "merges token-identical duplicates deterministically without calling Decisions API" do
      repo.upsert_notice(fp("a"), title: "Book Week Parade", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Book Week Parade Reminder", start_date: "2026-12-20", status: "pending")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "handles routine overlap, possible duplicate, distinct event, and disabled mode in fallback" do
      repo.upsert_notice(fp("a"), title: "Zone Athletics Carnival Gala", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Zone Athletics", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("c"), title: "Sport Uniform Day", start_date: "2026-12-21",
                                  year_groups: ["Year 2"], status: "pending")
      repo.upsert_notice(fp("d"), title: "Art Exhibition", start_date: "2026-12-22", status: "pending")
      repo.upsert_routine(fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                                     year_groups: ["Year 2"], status: "pending" })

      deduper = build_deduper(enabled: false)
      expect(decisions_client).not_to receive(:decide)
      result = deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1, flagged: 1))
      expect(repo.get_notice(fp("c"))[:status]).to eq("skipped")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
      expect(repo.get_notice(fp("d"))[:status]).to eq("pending")
    end

    it "resolves transitive duplicate chains into the highest-priority kept notice" do
      repo.upsert_notice(fp("a"), title: "Book Week Parade", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Book Week", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("c"), title: "Book Parade", start_date: "2026-12-20",
                                  location: "Library", status: "pending")

      allow(decisions_client).to receive(:decide) do |questions:, **|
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
      repo.upsert_notice(fp("a"), title: "Term 1 Welcome", start_date: "2026-02-01", status: "pending")
      repo.upsert_notice(fp("b"), title: "Term 4 Concert", start_date: "2026-12-01", status: "pending")
      expect(decisions_client).not_to receive(:decide)
      expect(build_deduper.run)
        .to eq(expected_counts)
    end

    it "ignores low-confidence routine picks" do
      repo.upsert_notice(fp("c"), title: "Concert Rehearsal", start_date: "2026-12-02", status: "pending")
      repo.upsert_routine(fp("r"), { title: "Band Practice", days_of_week: ["TU"], status: "pending" })
      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        routine_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("x") }
        { q_key => { "choice" => routine_id, "confidence" => 0.30 } }
      end
      expect(build_deduper.run)
        .to eq(expected_counts)
    end

    it "handles nil logger and missing dates gracefully in fallback mode" do
      repo.upsert_notice(fp("a"), title: "School Fair", start_date: nil, status: "pending")
      repo.upsert_notice(fp("b"), title: "Book Sale", start_date: "", status: "pending")
      deduper = build_deduper(decisions_client: nil, logger: nil)
      expect(deduper.run).to eq(expected_counts)
    end

    it "ignores low-confidence event picks and handles missing created_at timestamps" do
      repo.upsert_notice(fp("a"), title: "Cross Country", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("b"), title: "Music Night", start_date: "2026-12-20", status: "pending")
      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k != "new_item" }
        { q_key => { "choice" => target_id, "confidence" => 0.20 } }
      end
      expect(build_deduper(logger: nil).run)
        .to eq(expected_counts)
    end

    it "merges token-overlap duplicates at exactly 0.8 deterministically without calling Decisions API" do
      repo.upsert_notice(fp("a"), title: "Cross Country", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("b"), title: "Cross Country Run", start_date: "2026-12-20", status: "pending")
      expect(decisions_client).not_to receive(:decide)
      expect(build_deduper.run)
        .to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "prefers pending notices with more populated fields as the canonical copy" do
      repo.upsert_notice(fp("a"), title: "School Disco", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("b"), title: "School Disco Night", start_date: "2026-12-20",
                                  location: "Main Hall", start_time: "18:00", action_required: true, status: "pending")
      allow(decisions_client).to receive(:decide) do |input:, questions:|
        expect(input[:candidates].first[:title]).to eq("School Disco Night")
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k != "new_item" }
        { q_key => { "choice" => target_id, "confidence" => 0.95 } }
      end
      result = build_deduper.run
      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("a"))[:status]).to eq("merged")
    end

    it "merges exact [start_date, normalized_title] duplicates deterministically without calling Decisions API" do
      repo.upsert_notice(fp("a"), title: "End of Year Mass – Whole School", start_date: "2026-12-10",
                                  status: "approved")
      repo.upsert_notice(fp("b"), title: "End of Year Mass: Whole School", start_date: "2026-12-10",
                                  location: "School Hall", status: "pending")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("a"))[:location]).to eq("School Hall")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "merges reordered-title duplicates deterministically without calling Decisions API" do
      repo.upsert_notice(fp("a"), title: "School Band Semester 2 Concert", start_date: "2026-12-20",
                                  status: "approved")
      repo.upsert_notice(fp("b"), title: "Semester 2 School Band Concert", start_date: "2026-12-20",
                                  location: "Main Hall", status: "pending")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("a"))[:location]).to eq("Main Hall")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "merges identical-quote duplicates deterministically without calling Decisions API" do
      quote = "Join us for the Semester 2 Band Concert on Friday in the hall"
      repo.upsert_notice(fp("a"), title: "Semester 2 Concert", start_date: "2026-12-20",
                                  source_quote: quote, status: "approved")
      repo.upsert_notice(fp("b"), title: "Band Evening Recital", start_date: "2026-12-20",
                                  source_quote: quote, status: "pending")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "never merges away a calendar-linked pending source matching a reordered title variant" do
      repo.upsert_notice(fp("a"), title: "School Band Semester 2 Concert", start_date: "2026-12-20",
                                  status: "approved", sync_status: "synced", cal_event_id: "cal-1")
      repo.upsert_notice(fp("b"), title: "Semester 2 School Band Concert", start_date: "2026-12-20",
                                  status: "pending", cal_event_id: "cal-9")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:cal_event_id]).to eq("cal-9")
    end

    it "never merges into a skipped notice" do
      repo.upsert_notice(fp("a"), title: "School Band Semester 2 Concert", start_date: "2026-12-20",
                                  status: "skipped")
      repo.upsert_notice(fp("b"), title: "Semester 2 School Band Concert", start_date: "2026-12-20",
                                  status: "pending")

      expect(decisions_client).not_to receive(:decide)
      result = build_deduper.run

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
    end

    it "auto-merges Decisions picks at exactly 0.75 and flags at 0.74" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")

      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("n") }
        { q_key => { "choice" => target_id, "confidence" => 0.75 } }
      end
      expect(build_deduper.run).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "flags Decisions picks at 0.74 instead of auto-merging" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")

      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("n") }
        { q_key => { "choice" => target_id, "confidence" => 0.74 } }
      end
      expect(build_deduper.run).to eq(expected_counts(flagged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
    end

    it "uses individual probabilities for multi-copy clusters: merges a clear pick and flags a split pick" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival Copy A", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Athletics Carnival Copy B", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("c"), title: "Track and Field Day", start_date: "2026-12-20",
                                  location: "Oval", status: "pending")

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
      repo.upsert_notice(fp("a"), title: "Swimming Carnival", start_date: "2026-12-20",
                                  start_time: "09:00", year_groups: ["Year 3"], status: "approved")
      repo.upsert_notice(fp("b"), title: "Swimming Carnival", start_date: "2026-12-20",
                                  start_time: "11:00", year_groups: ["Year 5"], status: "pending")

      result = build_deduper(decisions_client: nil, enabled: false).run

      expect(result).to eq(expected_counts(flagged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
    end

    it "keeps the original canonical target when a conflicting duplicate intervenes (#9)" do
      repo.upsert_notice(fp("a"), title: "Swimming Carnival", start_date: "2026-12-20",
                                  start_time: "09:00", year_groups: ["Year 3"], status: "approved")
      repo.upsert_notice(fp("b"), title: "Swimming Carnival", start_date: "2026-12-20",
                                  start_time: "11:00", year_groups: ["Year 5"], status: "pending")
      repo.upsert_notice(fp("c"), title: "Swimming Carnival", start_date: "2026-12-20",
                                  start_time: "09:00", year_groups: ["Year 3"], location: "Pool", status: "pending")

      result = build_deduper(decisions_client: nil, enabled: false).run

      expect(result).to eq(expected_counts(merged: 1, flagged: 1))
      expect(repo.get_notice(fp("a"))[:location]).to eq("Pool")
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to eq(fp("a"))
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end

    it "merges a pending detached notice with a stale calendar id (#88)" do
      repo.upsert_notice(fp("a"), title: "Zone Swimming Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Zone Swimming Carnival", start_date: "2026-12-20",
                                  status: "pending", cal_event_id: "cal-stale", sync_status: "detached")

      result = build_deduper(decisions_client: nil, enabled: false).run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "falls back when Decisions answers are missing _dup entirely (#11 deduper analogue)" do
      notice_fp = fp("c")
      repo.upsert_notice(notice_fp, title: "Sport Uniform Day", start_date: "2026-12-21",
                                    year_groups: ["Year 2"], status: "pending")
      repo.upsert_routine(fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                                     year_groups: ["Year 2"], status: "pending" })
      allow(decisions_client).to receive(:decide).and_return({})

      result = build_deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(notice_fp)[:status]).to eq("skipped")
    end

    it "falls back when the _dup choice names a candidate outside the shortlist (#11 deduper analogue)" do
      notice_fp = fp("c")
      repo.upsert_notice(notice_fp, title: "Sport Uniform Day", start_date: "2026-12-21",
                                    year_groups: ["Year 2"], status: "pending")
      repo.upsert_routine(fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                                     year_groups: ["Year 2"], status: "pending" })
      allow(decisions_client).to receive(:decide) do |questions:, **|
        { questions.keys.first => { "choice" => "bogus", "confidence" => 0.95 } }
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(notice_fp)[:status]).to eq("skipped")
    end

    it "does not flag split Decisions mass via aggregate probability (deduper is individual-only, #12)" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Athletics Gala", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("c"), title: "Band Concert", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("d"), title: "Track Field Exhibition", start_date: "2026-12-20", status: "pending")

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
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("d"), title: "Sport Uniform Gala", start_date: "2026-12-21",
                                  year_groups: ["Year 2"], status: "pending")
      repo.upsert_routine(fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                                     year_groups: ["Year 2"], status: "pending" })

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

    it "skips the Decisions apply phase when decide advances the clock past the deadline (#13)" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")
      base = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      current = base
      clock = -> { current }
      deduper = build_deduper(clock: clock)
      allow(logger).to receive(:warn)
      allow(decisions_client).to receive(:decide) do |questions:, deadline:, **|
        expect(deadline).to eq(base + 50)
        current = base + 60
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("n") }
        { q_key => { "choice" => target_id, "confidence" => 0.95 } }
      end

      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end

    it "never starts fallback writes after the deadline has expired (#13)" do
      repo.upsert_notice(fp("c"), title: "Sport Uniform Day", start_date: "2026-12-21",
                                  year_groups: ["Year 2"], status: "pending")
      repo.upsert_routine(fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                                     year_groups: ["Year 2"], status: "pending" })
      base = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      current = base
      clock = -> { current }
      deduper = build_deduper(clock: clock)
      allow(decisions_client).to receive(:decide) do |**|
        current = base + 60
        raise SchoolBell::Extraction::DecisionError, "timeout"
      end

      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("c"))[:status]).to eq("pending")
    end

    it "does not skip a notice approved and calendar-linked while Decisions was in flight (#15)" do
      notice_fp = fp("c")
      repo.upsert_notice(notice_fp, title: "Weekly Sport Uniform", start_date: "2026-12-21",
                                    year_groups: ["Year 2"], status: "pending")
      repo.upsert_routine(fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                                     year_groups: ["Year 2"], status: "pending" })
      allow(decisions_client).to receive(:decide) do |questions:, **|
        repo.update_notice_sync(notice_fp, status: "approved", cal_event_id: "cal-1", sync_status: "synced")
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("x") }
        { q_key => { "choice" => target_id, "confidence" => 0.92 } }
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts)
      kept = repo.get_notice(notice_fp)
      expect(kept[:status]).to eq("approved")
      expect(kept[:cal_event_id]).to eq("cal-1")
    end

    it "does not flag a notice approved and calendar-linked while Decisions was in flight (#15)" do
      repo.upsert_notice(fp("a"), title: "Athletics Day", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "School Sports Fun", start_date: "2026-12-20", status: "pending")
      allow(decisions_client).to receive(:decide) do |questions:, **|
        repo.update_notice_sync(fp("b"), status: "approved", cal_event_id: "cal-1", sync_status: "synced")
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("n") }
        { q_key => { "choice" => target_id, "confidence" => 0.62 } }
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts)
      kept = repo.get_notice(fp("b"))
      expect(kept[:status]).to eq("approved")
      expect(kept[:possible_duplicate_of].to_s).to eq("")
    end

    it "continues past an already-merged ArgumentError for one source (#16 caller side, #14)" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("c"), title: "Band Exhibition Gala", start_date: "2026-12-20", status: "pending")
      allow(logger).to receive(:warn)
      allow(decisions_client).to receive(:decide) do |questions:, **|
        answers = {}
        questions.each do |q_key, q_body|
          by_title = q_body[:criteria].invert
          answers[q_key] = { "choice" => by_title["Athletics Carnival"], "confidence" => 0.95 }
        end
        answers
      end
      allow(repo).to receive(:merge_notice_into).and_wrap_original do |original, src, tgt|
        raise ArgumentError, "Source notice #{src} already merged into another event" if src == fp("b")

        original.call(src, tgt)
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "dedup_sweep_item_failed", fingerprint: fp("b"), error_class: "ArgumentError"))
    end

    it "continues past a skip failure for one source (#14)" do
      repo.upsert_notice(fp("b"), title: "Weekly Sport Uniform", start_date: "2026-12-21",
                                  year_groups: ["Year 2"], status: "pending")
      repo.upsert_notice(fp("c"), title: "Sport Uniform Week", start_date: "2026-12-21",
                                  year_groups: ["Year 2"], status: "pending")
      repo.upsert_routine(fp("r"), { title: "Sport Uniform", days_of_week: ["MO"],
                                     year_groups: ["Year 2"], status: "pending" })
      allow(logger).to receive(:warn)
      allow(decisions_client).to receive(:decide) do |questions:, **|
        answers = {}
        questions.each do |q_key, q_body|
          by_title = q_body[:criteria].invert
          answers[q_key] = { "choice" => by_title["Sport Uniform"], "confidence" => 0.92 }
        end
        answers
      end
      allow(repo).to receive(:skip_notice_if_pending_unlinked).and_wrap_original do |original, src|
        raise "transient Firestore failure" if src == fp("b")

        original.call(src)
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("c"))[:status]).to eq("skipped")
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "dedup_sweep_item_failed", fingerprint: fp("b"), error_class: "RuntimeError"))
    end

    it "continues past a flag failure for one source (#14)" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("c"), title: "Band Concert Exhibition", start_date: "2026-12-20", status: "pending")
      allow(logger).to receive(:warn)
      allow(decisions_client).to receive(:decide) do |questions:, **|
        answers = {}
        questions.each do |q_key, q_body|
          by_title = q_body[:criteria].invert
          answers[q_key] = { "choice" => by_title["Athletics Carnival"], "confidence" => 0.62 }
        end
        answers
      end
      flag_stub = allow(repo).to receive(:flag_notice_possible_duplicate_if_pending_unlinked)
      flag_stub.and_wrap_original do |original, src, **kwargs|
        raise "transient Firestore failure" if src == fp("b")

        original.call(src, **kwargs)
      end

      result = build_deduper.run

      expect(result).to eq(expected_counts(flagged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of].to_s).to eq("")
      expect(repo.get_notice(fp("c"))[:possible_duplicate_of]).to eq(fp("a"))
      expect(logger).to have_received(:warn)
        .with(hash_including(event: "dedup_sweep_item_failed", fingerprint: fp("b"), error_class: "RuntimeError"))
    end

    it "ranks the shortlist jointly so routines and relevant tail notices survive the 249 cap (#33 deduper site)" do
      260.times do |i|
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
      expect(criteria.size).to be <= 250
      expect(criteria.key("Sport Uniform")).to start_with("x")
      expect(criteria.key("Sport Uniform Extra")).to start_with("n")
    end
  end

  describe "deadline expiry between sweep phases (#13)" do
    # Returns a clock that stays before the deadline for the first
    # `threshold` calls and jumps past it afterwards.
    def counting_clock(threshold)
      base = 1_000.0
      calls = 0
      clock = lambda do
        calls += 1
        calls > threshold ? base + 60 : base
      end
      [clock, base]
    end

    before do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")
    end

    it "returns partial counts when the deadline expires right after the canonical phase" do
      clock, base = counting_clock(2)
      allow(logger).to receive(:warn)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end

    it "keeps the unprocessed tail when the deadline expires mid canonical phase and tolerates a nil logger" do
      clock, base = counting_clock(1)
      deduper = build_deduper(clock: clock, logger: nil)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("a"))[:status]).to eq("approved")
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
    end

    it "returns partial counts when the deadline expires right after the deterministic phase" do
      clock, base = counting_clock(5)
      allow(logger).to receive(:warn)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end

    it "keeps the unprocessed tail when the deadline expires mid deterministic phase" do
      clock, base = counting_clock(4)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
    end

    it "does not call Decisions when the deadline expires between batching and resolution" do
      clock, base = counting_clock(6)
      allow(logger).to receive(:warn)
      deduper = build_deduper(clock: clock)

      expect(decisions_client).not_to receive(:decide)
      result = deduper.run(deadline: base + 50)

      expect(result).to eq(expected_counts)
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(logger).to have_received(:warn).with(hash_including(event: "dedup_sweep_deadline_exceeded"))
    end
  end

  describe "resolution and fallback guards" do
    it "treats non-Hash Decisions answers as missing when validating dup answers" do
      deduper = build_deduper
      entries = [{ id: "p1", shortlist: [{ id: "n0" }] }]

      expect { deduper.send(:validate_decisions_answers!, entries, "junk") }
        .to raise_error(SchoolBell::Extraction::DecisionError, /missing usable p1_dup/)
    end

    it "refuses to merge a source into itself after following the merged_into chain" do
      deduper = build_deduper
      state = { merged_into: { fp("b") => fp("a") }, skipped: Set.new, counts: expected_counts }
      source = { fingerprint: fp("a"), status: "pending", title: "Source" }
      cand = { kind: :event, item: { fingerprint: fp("b"), title: "Target" } }

      deduper.send(:apply_match, source, cand, 0.95, state, thresholds: { auto: 0.9, flag: 0.5 })

      expect(state[:counts]).to eq(expected_counts)
      expect(state[:skipped]).to eq(Set.new)
    end

    it "does not merge a source that is no longer pending and unlinked" do
      deduper = build_deduper
      state = { merged_into: {}, skipped: Set.new, counts: expected_counts }
      source = { fingerprint: fp("a"), status: "approved", cal_event_id: "cal-1", sync_status: "synced" }

      result = deduper.send(:merge_duplicate, source, fp("b"), state)

      expect(result).to be_nil
      expect(state[:counts]).to eq(expected_counts)
      expect(state[:skipped]).to eq(Set.new)
    end

    it "follows merged_into chains to the root and stops safely on a cycle" do
      deduper = build_deduper

      expect(deduper.send(:resolve_target_fp, fp("a"), { fp("a") => fp("b"), fp("b") => fp("c") })).to eq(fp("c"))
      expect(deduper.send(:resolve_target_fp, fp("a"), { fp("a") => fp("b"), fp("b") => fp("a") })).to eq(fp("a"))
    end

    it "skips a repeated source entry once it has been merged in the same batch" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")
      source = repo.get_notice(fp("b"))
      cand = { kind: :event, item: { fingerprint: fp("a"), title: "Athletics Carnival" } }
      entries = [{ notice: source }, { notice: source }]
      counts = expected_counts
      calls = 0

      build_deduper(decisions_client: nil, enabled: false)
        .send(:apply_entries, entries, counts, thresholds: { auto: 0.9, flag: 0.5 }) do |_entry|
          calls += 1
          [cand, 0.95]
        end

      expect(calls).to eq(1)
      expect(counts).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
      expect(repo.get_notice(fp("b"))[:merged_into]).to eq(fp("a"))
    end

    it "maps a deterministic fallback event match to the shortlist candidate at the high-overlap score" do
      deduper = build_deduper(decisions_client: nil, enabled: false)
      source = { title: "Semester 2 School Band Concert", start_date: "2026-11-10",
                 fingerprint: fp("b"), status: "pending" }
      target_item = { title: "School Band Semester 2 Concert", start_date: "2026-11-10",
                      fingerprint: fp("a"), status: "approved" }
      cand = { id: "n0", kind: :event, item: target_item }

      matched, score = deduper.send(:best_fallback_match, source, [cand])

      expect(matched).to eq(cand)
      expect(score).to eq(SchoolBell::Calendar::DuplicateMatcherFallback::HIGH_OVERLAP)
    end

    it "continues past an item failure with a nil logger" do
      repo.upsert_notice(fp("a"), title: "Athletics Carnival", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Track Exhibition Gala", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("c"), title: "Band Exhibition Gala", start_date: "2026-12-20", status: "pending")
      allow(decisions_client).to receive(:decide) do |questions:, **|
        answers = {}
        questions.each do |q_key, q_body|
          by_title = q_body[:criteria].invert
          answers[q_key] = { "choice" => by_title["Athletics Carnival"], "confidence" => 0.95 }
        end
        answers
      end
      allow(repo).to receive(:merge_notice_into).and_wrap_original do |original, src, tgt|
        raise ArgumentError, "Source notice #{src} already merged into another event" if src == fp("b")

        original.call(src, tgt)
      end

      result = build_deduper(logger: nil).run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end
  end
end
