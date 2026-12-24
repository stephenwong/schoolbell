# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../support/notice_deduplicator_context"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/dedup/notice_deduplicator"

RSpec.describe SchoolBell::Dedup::NoticeDeduplicator do
  include_context "notice deduplicator"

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

    it "leaves two events alone when one changes while they are being compared" do
      seed_notice("a", title: "Swimming Carnival")
      seed_notice("b", title: "Primary Swim Gala")
      stub_decisions_pick(decisions_client) { repo.update_notice_fields(fp("b"), start_date: "2027-05-20") }

      expect(build_deduper.run).to eq(expected_counts(incomplete: 1))
      expect(repo.list_notices.map { |notice| notice[:start_date] }).to contain_exactly("2026-12-20", "2027-05-20")
    end

    it "merges several copies into one event, each with something the others don't have" do
      seed_notice("a", title: "Swimming Carnival", location: "Aquatic Centre", deadline: "2026-12-01")
      seed_notice("b", title: "Swimming Carnival", start_time: "09:15")
      seed_notice("c", title: "Swimming Carnival", end_date: "2026-12-21")

      expect(build_deduper(decisions_client: nil, enabled: false).run).to eq(expected_counts(merged: 2))
      expect(repo.list_notices).to contain_exactly(
        a_hash_including(location: "Aquatic Centre", start_time: "09:15", end_date: "2026-12-21")
      )
    end

    it "follows merged_into chains to the root and stops safely on a cycle" do
      deduper = build_deduper

      expect(deduper.send(:resolve_target_fp, fp("a"), { fp("a") => fp("b"), fp("b") => fp("c") })).to eq(fp("c"))
      expect(deduper.send(:resolve_target_fp, fp("a"), { fp("a") => fp("b"), fp("b") => fp("a") })).to eq(fp("a"))
    end

    it "skips a repeated source entry once it has been merged in the same batch" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
      source = repo.get_notice(fp("b"))
      cand = { kind: :event, item: { fingerprint: fp("a"), title: "Athletics Carnival" } }
      entries = Array.new(2) { { notice: source, shortlist: [cand] } }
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
      expect(score).to eq(SchoolBell::Dedup::DuplicateMatcherFallback::HIGH_OVERLAP)
    end

    it "leaves an event alone when it was moved while the check was waiting" do
      seed_notice("a", title: "Swimming Carnival", status: "approved")
      seed_notice("b", title: "Primary Gala")
      stub_decisions_pick(decisions_client) { repo.update_notice_fields(fp("b"), start_date: "2027-05-20") }

      expect(build_deduper.run).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("b"))).to include(status: "pending", start_date: "2027-05-20")
    end

    { location: "School Hall", year_groups: ["Year 5"] }.each do |field, value|
      it "leaves an event alone when its #{field} changed while the check was waiting" do
        seed_notice("a", title: "Swimming Carnival", location: "Library", status: "approved")
        seed_notice("b", title: "Primary Gala")
        stub_decisions_pick(decisions_client) { repo.update_notice_fields(fp("b"), field => value) }

        expect(build_deduper.run).to eq(expected_counts(incomplete: 1))
        expect(repo.get_notice(fp("b"))).to include(status: "pending", field => value)
      end
    end

    it "doesn't skip an event as a routine's reminder, or flag it, when it was moved during the wait" do
      upsert_sport_routine(title: "Library Day", days_of_week: ["SU"])
      seed_notice("b", title: "Library borrowing")
      stub_decisions_pick(decisions_client, prefix: "x") do
        repo.update_notice_fields(fp("b"), title: "Library fair", start_date: "2027-05-20")
      end

      expect(build_deduper.run).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("b"))).to include(status: "pending", start_date: "2027-05-20")

      seed_notice("c", title: "Library sale", status: "approved", start_date: "2027-05-20")
      stub_decisions_pick(decisions_client, prefix: "n", confidence: 0.6) do
        repo.update_notice_fields(fp("b"), start_date: "2027-06-20")
      end
      expect(build_deduper.run).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("b"))[:possible_duplicate_of]).to be_nil
    end

    it "continues past an item failure with a nil logger" do
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
      seed_notice("c", title: "Band Exhibition Gala")
      stub_decisions_pick_by_title(decisions_client, title: "Athletics Carnival", confidence: 0.95)
      stub_repo_failure(repo, :merge_notice_into, fp("b"),
                        error: ->(src) { ArgumentError.new("Source notice #{src} already merged into another event") })

      result = build_deduper(logger: nil).run

      expect(result).to eq(expected_counts(merged: 1, incomplete: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end
  end
end
