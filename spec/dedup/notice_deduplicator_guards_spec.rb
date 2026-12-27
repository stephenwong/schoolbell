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

    it "merges several copies into one event, each with something the others don't have" do
      seed_notice("a", title: "Swimming Carnival", location: "Aquatic Centre", deadline: "2026-12-01")
      seed_notice("b", title: "Swimming Carnival", start_time: "09:15")
      seed_notice("c", title: "Swimming Carnival", end_date: "2026-12-21")

      expect(build_deduper(decisions_client: nil, enabled: false).run).to eq(expected_counts(merged: 2))
      expect(repo.list_notices).to contain_exactly(
        a_hash_including(location: "Aquatic Centre", start_time: "09:15", end_date: "2026-12-21")
      )
    end

    it "asks a parent when a merge would undo a box they ticked, or an answer they gave" do
      asked = [[:all_day, true, {}], [:no_school, true, { no_school: false }],
               [:no_school, false, { no_school: true }]].map do |field, typed, others|
        fresh_repo!
        seed_notice("a", title: "Swimming Carnival", start_time: "09:15", location: "Aquatic Centre")
        repo.update_notice_fields(fp("a"), others) if others.any?
        seed_notice("b", title: "Swimming Carnival", start_time: "09:15")
        repo.update_notice_fields(fp("b"), field => typed)
        build_deduper(decisions_client: nil, enabled: false).run
      end

      expect(asked).to all(eq(expected_counts(flagged: 1)))
    end

    it "keeps what a parent cleared on a copy cleared after a merge and another scan" do
      kept = { location: "Oval", action_required: true }.to_h do |field, said|
        fresh_repo!
        seed_notice("a", title: "Swimming Carnival", status: "approved")
        seed_notice("b", title: "Swimming Carnival", field => said)
        repo.update_notice_fields(fp("b"), field => (false if said == true))
        build_deduper(decisions_client: nil, enabled: false).run
        expect(repo.get_notice(fp("b"))[:status]).to eq("merged")
        seed_notice("b", title: "Swimming Carnival", field => said)
        [field, repo.get_notice(fp("a"))[field] || nil]
      end

      expect(kept).to eq(location: nil, action_required: nil)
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

    it "leaves both events alone when either changes while they are being compared" do
      changes = {
        "title" => ["b", { title: "Junior Gala" }, "approved"],
        "start date" => ["b", { start_date: "2027-05-20" }, "pending"],
        "end date" => ["b", { end_date: "2026-12-22" }, "approved"],
        "start time" => ["b", { start_time: "10:00" }, "pending"],
        "location" => ["b", { location: "School Hall" }, "approved"],
        "year groups" => ["b", { year_groups: ["Year 5"] }, "pending"],
        "the kept event's date" => ["a", { start_date: "2027-05-20" }, "approved"]
      }

      outcomes = changes.transform_values do |char, change, first_status|
        fresh_repo!
        seed_notice("a", title: "Swimming Carnival", status: first_status)
        seed_notice("b", title: "Primary Gala")
        stub_decisions_pick(decisions_client) { repo.update_notice_fields(fp(char), **change) }
        [build_deduper.run, repo.get_notice(fp("b"))[:status], repo.get_notice(fp(char)).slice(*change.keys)]
      end

      expected = changes.transform_values { |_, change, _| [expected_counts(incomplete: 1), "pending", change] }
      expect(outcomes).to eq(expected)
    end

    it "keeps a skip that the other parent made while they were being compared" do
      left = %w[a b].to_h do |char|
        fresh_repo!
        seed_notice("a", title: "Swimming Carnival")
        seed_notice("b", title: "Primary Gala")
        stub_decisions_pick(decisions_client) { repo.update_notice_sync(fp(char), status: "skipped") }
        build_deduper.run
        [char, %w[a b].map { |id| repo.get_notice(fp(id))[:status] }]
      end

      expect(left).to eq("a" => %w[skipped pending], "b" => %w[pending skipped])
    end

    it "does not merge an event into one that this run has just left out as a reminder" do
      upsert_sport_routine
      seed_notice("a", title: "Sport Uniform Gala", start_date: "2026-12-21", location: "Hall")
      seed_notice("b", title: "Track Exhibition", start_date: "2026-12-21")
      allow(decisions_client).to receive(:decide) do |questions:, **|
        questions.to_h do |key, question|
          [key, { "choice" => question[:criteria].keys.first, "confidence" => 0.95 }]
        end
      end

      expect(build_deduper.run).to eq(expected_counts(routine_overlaps: 1))
      expect(repo.get_notice(fp("b"))[:status]).to eq("pending")
    end

    it "merges with the plain rules' own match, after two years' cards were kept apart" do
      seed_notice("a", title: "Swimming Carnival", year_groups: ["Year 5"], status: "approved")
      seed_notice("b", title: "Swimming Carnival", year_groups: ["Year 6"])
      seed_notice("c", title: "Zone Swimming Carnival", year_groups: ["Years 5-6"])

      expect(build_deduper(decisions_client: nil).run).to include(merged: 2)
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

    it "doesn't merge away an answer about school that a parent gave during the wait" do
      seed_notice("a", title: "Pupil Free Day", start_date: "2027-05-20")
      seed_notice("b", title: "Staff development day - pupil free", start_date: "2027-05-20")
      repo.update_notice_fields(fp("a"), no_school: true)
      stub_decisions_pick(decisions_client) { repo.update_notice_fields(fp("b"), no_school: false) }

      expect(build_deduper.run).to eq(expected_counts(incomplete: 1))
      expect(repo.get_notice(fp("b"))).to include(status: "pending", no_school: false)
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
