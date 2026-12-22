# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../support/notice_deduplicator_context"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/calendar/notice_deduplicator"

RSpec.describe SchoolBell::Calendar::NoticeDeduplicator do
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
      seed_notice("a", title: "Athletics Carnival", status: "approved")
      seed_notice("b", title: "Track Exhibition Gala")
      seed_notice("c", title: "Band Exhibition Gala")
      stub_decisions_pick_by_title(decisions_client, title: "Athletics Carnival", confidence: 0.95)
      stub_repo_failure(repo, :merge_notice_into, fp("b"),
                        error: ->(src) { ArgumentError.new("Source notice #{src} already merged into another event") })

      result = build_deduper(logger: nil).run

      expect(result).to eq(expected_counts(merged: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
      expect(repo.get_notice(fp("c"))[:status]).to eq("merged")
    end
  end
end
