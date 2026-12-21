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

  describe "#run" do
    it "returns zero counts without calling Decisions API when fewer than 2 items exist" do
      repo.upsert_notice(fp("a"), title: "Swimming Carnival", start_date: "2026-12-20", status: "pending")
      deduper = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger)

      expect(decisions_client).not_to receive(:decide)
      expect(deduper.run).to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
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

      deduper = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger)
      result = deduper.run

      expect(result).to eq({ merged: 1, routine_overlaps: 0, flagged: 0 })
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

      deduper = described_class.new(repo: repo, decisions_client: nil, enabled: false, logger: logger)
      expect(deduper.run).to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
      expect(repo.get_notice(notice_fp)[:status]).to eq("pending")
    end

    it "treats missing or non-Time created_at as lowest priority in priority_key" do
      deduper = described_class.new(repo: repo, decisions_client: nil, enabled: false, logger: logger)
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

      deduper = described_class.new(repo: repo, decisions_client: nil, enabled: false, logger: nil)
      result = deduper.run
      expect(result).to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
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

      deduper = described_class.new(repo: repo, decisions_client: nil, enabled: false, logger: nil)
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
      deduper = described_class.new(repo: repo, decisions_client: decisions_client, enabled: true, logger: nil)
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

      deduper = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger)
      result = deduper.run

      expect(result).to eq({ merged: 0, routine_overlaps: 1, flagged: 0 })
      expect(repo.get_notice(notice_fp)[:status]).to eq("skipped")
    end

    it "flags borderline duplicates (0.45..0.85) without auto-skipping" do
      target_fp = fp("a")
      maybe_fp = fp("b")
      repo.upsert_notice(target_fp, title: "Athletics Day", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(maybe_fp, title: "School Sports Fun", start_date: "2026-12-20", status: "pending")

      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("n") }
        { q_key => { "choice" => target_id, "confidence" => 0.62 } }
      end

      deduper = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger)
      result = deduper.run

      expect(result).to eq({ merged: 0, routine_overlaps: 0, flagged: 1 })
      flagged = repo.get_notice(maybe_fp)
      expect(flagged[:status]).to eq("pending")
      expect(flagged[:possible_duplicate_of]).to eq(target_fp)
      expect(flagged[:possible_duplicate_title]).to eq("Athletics Day")
    end

    it "never auto-skips already-approved notices even when two approved notices look identical" do
      repo.upsert_notice(fp("a"), title: "Book Week Parade", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Book Week Parade 2026", start_date: "2026-12-20", status: "approved")

      deduper = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger)
      expect(decisions_client).not_to receive(:decide)
      expect(deduper.run).to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
      expect(repo.get_notice(fp("a"))[:status]).to eq("approved")
      expect(repo.get_notice(fp("b"))[:status]).to eq("approved")
    end

    it "falls back to pure-Ruby matcher when Decisions API fails" do
      repo.upsert_notice(fp("a"), title: "Book Week Parade", start_date: "2026-12-20", status: "approved")
      repo.upsert_notice(fp("b"), title: "Book Week Parade Reminder", start_date: "2026-12-20", status: "pending")

      allow(decisions_client).to receive(:decide)
        .and_raise(SchoolBell::Extraction::DecisionError, "Decisions API error (HTTP 500)")

      deduper = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger)
      expect(logger).to receive(:warn).with(hash_including(event: "dedup_sweep_fallback"))
      result = deduper.run

      expect(result).to eq({ merged: 1, routine_overlaps: 0, flagged: 0 })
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

      deduper = described_class.new(repo: repo, decisions_client: decisions_client, enabled: false, logger: logger)
      expect(decisions_client).not_to receive(:decide)
      result = deduper.run

      expect(result).to eq({ merged: 0, routine_overlaps: 1, flagged: 1 })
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

      deduper = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger)
      result = deduper.run

      expect(result).to eq({ merged: 2, routine_overlaps: 0, flagged: 0 })
      expect(repo.get_notice(fp("a"))[:location]).to eq("Library")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end

    it "skips Decisions call when pending notices have no in-window candidates" do
      repo.upsert_notice(fp("a"), title: "Term 1 Welcome", start_date: "2026-02-01", status: "pending")
      repo.upsert_notice(fp("b"), title: "Term 4 Concert", start_date: "2026-12-01", status: "pending")
      expect(decisions_client).not_to receive(:decide)
      expect(described_class.new(repo: repo, decisions_client: decisions_client, logger: logger).run)
        .to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
    end

    it "ignores low-confidence routine picks" do
      repo.upsert_notice(fp("c"), title: "Concert Rehearsal", start_date: "2026-12-02", status: "pending")
      repo.upsert_routine(fp("r"), { title: "Band Practice", days_of_week: ["TU"], status: "pending" })
      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        routine_id = questions[q_key][:criteria].keys.find { |k| k.start_with?("x") }
        { q_key => { "choice" => routine_id, "confidence" => 0.30 } }
      end
      expect(described_class.new(repo: repo, decisions_client: decisions_client, logger: logger).run)
        .to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
    end

    it "handles nil logger and missing dates gracefully in fallback mode" do
      repo.upsert_notice(fp("a"), title: "School Fair", start_date: nil, status: "pending")
      repo.upsert_notice(fp("b"), title: "Book Sale", start_date: "", status: "pending")
      deduper = described_class.new(repo: repo, decisions_client: nil, logger: nil)
      expect(deduper.run).to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
    end

    it "ignores low-confidence event picks and handles missing created_at timestamps" do
      repo.upsert_notice(fp("a"), title: "Cross Country", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("b"), title: "Music Night", start_date: "2026-12-20", status: "pending")
      allow(decisions_client).to receive(:decide) do |questions:, **|
        q_key = questions.keys.first
        target_id = questions[q_key][:criteria].keys.find { |k| k != "new_item" }
        { q_key => { "choice" => target_id, "confidence" => 0.20 } }
      end
      expect(described_class.new(repo: repo, decisions_client: decisions_client, logger: nil).run)
        .to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
    end

    it "ignores new_item answers and skips duplicate detection when target is already skipped" do
      repo.upsert_notice(fp("a"), title: "Cross Country", start_date: "2026-12-20", status: "pending")
      repo.upsert_notice(fp("b"), title: "Cross Country Run", start_date: "2026-12-20", status: "pending")
      allow(decisions_client).to receive(:decide) do |questions:, **|
        { questions.keys.first => { "choice" => "new_item", "confidence" => 0.99 } }
      end
      expect(described_class.new(repo: repo, decisions_client: decisions_client, logger: logger).run)
        .to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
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
      result = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger).run
      expect(result).to eq({ merged: 1, routine_overlaps: 0, flagged: 0 })
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("a"))[:status]).to eq("merged")
    end

    it "merges exact [start_date, normalized_title] duplicates deterministically without calling Decisions API" do
      repo.upsert_notice(fp("a"), title: "End of Year Mass – Whole School", start_date: "2026-12-10",
                                  status: "approved")
      repo.upsert_notice(fp("b"), title: "End of Year Mass: Whole School", start_date: "2026-12-10",
                                  location: "School Hall", status: "pending")

      expect(decisions_client).not_to receive(:decide)
      result = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger).run

      expect(result).to eq({ merged: 1, routine_overlaps: 0, flagged: 0 })
      expect(repo.get_notice(fp("a"))[:location]).to eq("School Hall")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
    end

    it "uses extract_duplicate_choice to merge multi-copy clusters even when probability splits" do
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

      result = described_class.new(repo: repo, decisions_client: decisions_client, logger: logger).run
      expect(result).to eq({ merged: 2, routine_overlaps: 0, flagged: 0 })
      expect(repo.get_notice(fp("a"))[:location]).to eq("Oval")
      expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end
  end
end
