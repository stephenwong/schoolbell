# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/store/notice_store"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../../lib/dedup/notice_deduplicator"

RSpec.describe "Deduplication contract parity" do
  # Literal numbers, read where the code reads them, so that a changed limit fails here.
  it "locks the limits both engines share" do
    policy = SchoolBell::Dedup::DedupPolicy
    fallback = SchoolBell::Dedup::DuplicateMatcherFallback
    limits = {
      "high and medium overlap" => [fallback::HIGH_OVERLAP, fallback::MED_OVERLAP],
      "window in days" => fallback::CANDIDATE_WINDOW_DAYS,
      "choice options and shortlist" => [policy::MAX_CHOICE_OPTIONS, policy::SHORTLIST_LIMIT],
      "mentions kept and read" => [SchoolBell::Dedup::DuplicateMatcher::MAX_MENTIONS,
                                   SchoolBell::Store::NoticeStore::MAX_MENTIONS],
      "merge and possible duplicate" => [policy::AUTO_MERGE_THRESHOLD, policy::POSSIBLE_DUP_THRESHOLD],
      "drop and review relevance" => [policy::DROP_RELEVANCE_THRESHOLD, policy::REVIEW_RELEVANCE_THRESHOLD]
    }

    expect(limits).to eq(
      "high and medium overlap" => [0.8, 0.5], "window in days" => 30, "choice options and shortlist" => [250, 249],
      "mentions kept and read" => [5, 5], "merge and possible duplicate" => [0.75, 0.45],
      "drop and review relevance" => [0.35, 0.70]
    )
  end

  # #217: behavioral parity through both public entry points. The same
  # logical candidate set is fed to DuplicateMatcher#match_all (existing
  # notices listed in deduper-priority order, so the enumerate-position
  # tie-break idx aligns) and to NoticeDeduplicator#run (source notice
  # last in priority — pending, no detail fields, largest fingerprint —
  # so every matcher candidate counts as "earlier"). Candidate dates all
  # differ from the source date (but stay inside the 30-day window) so
  # neither the canonical nor the deterministic pre-phases consume the
  # source before ranking. The expected order exercises every rank key:
  # similarity desc, approved before pending, date proximity, then idx.
  it "ranks the identical logical candidate set identically in both engines (#217)" do
    candidates = [
      { title: "Gala Evening Swimming", start_date: "2026-11-20", status: "approved" },
      { title: "Swimming Gala Evening", start_date: "2026-11-11", status: "approved" },
      { title: "Evening Gala Carnival Swimming", start_date: "2026-11-15", status: "pending" },
      { title: "Carnival Gala Evening", start_date: "2026-11-11", status: "pending" },
      { title: "Swimming Carnival", start_date: "2026-11-12", status: "pending" },
      { title: "Carnival Swimming", start_date: "2026-11-08", status: "pending" }
    ]
    routine_title = "Swimming Carnival Gala"
    source_title = "Swimming Carnival Gala Evening"
    source_date = "2026-11-10"
    expected_titles = [
      "Evening Gala Carnival Swimming", # similarity 1.0 (pending still wins on similarity)
      "Swimming Gala Evening",          # 0.857 approved, date distance 1
      "Gala Evening Swimming",          # 0.857 approved, date distance 10
      "Carnival Gala Evening",          # 0.857 pending, date distance 1 (approved rank precedes date)
      routine_title,                    # 0.857 pending, no date (infinite distance)
      "Swimming Carnival",              # 0.667 pending, distance 2, earlier idx
      "Carnival Swimming"               # 0.667 pending, distance 2, later idx
    ]
    candidate_titles = ->(criteria) { criteria.except("new_item").values }

    # Matcher side: one new event against the existing notices/routine.
    matcher_client = double("matcher decisions client")
    matcher_captured = {}
    allow(matcher_client).to receive(:decide) do |**kwargs|
      matcher_captured[:questions] = kwargs[:questions]
      { "e0_rel" => { "score" => 0.95 }, "e0_dup" => { "choice" => "new_item", "confidence" => 0.9 } }
    end
    matcher = SchoolBell::Dedup::DuplicateMatcher.new(decisions_client: matcher_client, enabled: true)
    existing_notices = candidates.each_with_index.map do |cand, idx|
      { "title" => cand[:title], "start_date" => cand[:start_date], "status" => cand[:status],
        "fingerprint" => format("%064d", idx + 1) }
    end
    existing_routines = [
      { "title" => routine_title, "days_of_week" => ["MO"], "year_groups" => ["Year 2"],
        "fingerprint" => "d" * 64 }
    ]
    matcher_result = matcher.match_all(
      events: [{ "title" => source_title, "start_date" => source_date, "year_groups" => ["Year 2"] }],
      routines: [], existing_notices: existing_notices, existing_routines: existing_routines
    )
    expect(matcher_result[:events].first[:action]).to eq(:new)
    matcher_titles = candidate_titles.call(matcher_captured[:questions]["e0_dup"][:criteria])

    # Deduper side: the same set stored as notices (seeded in matcher
    # input/priority order, ascending fingerprints as the created_at
    # backstop) plus the same routine; the source notice goes in last.
    repo = SchoolBell::Store::FirestoreRepo.new(client: FakeFirestore::Client.new({}), prefix: "test_")
    candidates.each_with_index do |cand, idx|
      repo.upsert_notice(format("%064d", idx + 1),
                         title: cand[:title], start_date: cand[:start_date], status: cand[:status],
                         location: "Hall")
    end
    repo.upsert_notice("f" * 64, title: source_title, start_date: source_date,
                                 status: "pending", year_groups: ["Year 2"])
    repo.upsert_routine("d" * 64, { title: routine_title, days_of_week: ["MO"],
                                    year_groups: ["Year 2"], status: "pending" })
    deduper_client = double("deduper decisions client")
    deduper_captured = {}
    allow(deduper_client).to receive(:decide) do |**kwargs|
      deduper_captured[:questions] = kwargs[:questions]
      kwargs[:questions].transform_values { |_| { "choice" => "new_item", "confidence" => 0.9 } }
    end
    deduper = SchoolBell::Dedup::NoticeDeduplicator.new(
      repo: repo, decisions_client: deduper_client, logger: double("logger", info: nil, warn: nil)
    )
    expect(deduper.run).to eq({ merged: 0, routine_overlaps: 0, flagged: 0, incomplete: 0 })
    # Only the source entry's shortlist contains every candidate title
    # (each earlier pending entry excludes itself and later notices).
    source_question = deduper_captured[:questions].values.find do |question|
      question[:criteria].value?("Carnival Swimming")
    end
    expect(source_question).not_to be_nil
    deduper_titles = candidate_titles.call(source_question[:criteria])

    expect(matcher_titles).to eq(expected_titles)
    expect(deduper_titles).to eq(expected_titles)
    expect(deduper_titles).to eq(matcher_titles)
  end
end
