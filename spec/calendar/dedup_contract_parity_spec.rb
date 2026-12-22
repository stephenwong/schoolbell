# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/store/notice_store"
require_relative "../../lib/calendar/duplicate_matcher"
require_relative "../../lib/calendar/notice_deduplicator"

RSpec.describe "Deduplication contract parity" do
  it "locks shared thresholds, window, and choice-option limits" do
    expect(SchoolBell::Calendar::DuplicateMatcher::AUTO_MERGE_THRESHOLD).to eq(0.75)
    expect(SchoolBell::Calendar::DuplicateMatcher::POSSIBLE_DUP_THRESHOLD).to eq(0.45)
    expect(SchoolBell::Calendar::DuplicateMatcher::DROP_RELEVANCE_THRESHOLD).to eq(0.35)
    expect(SchoolBell::Calendar::DuplicateMatcher::REVIEW_RELEVANCE_THRESHOLD).to eq(0.70)
    expect(SchoolBell::Calendar::NoticeDeduplicator::AUTO_MERGE_THRESHOLD).to eq(0.75)
    expect(SchoolBell::Calendar::NoticeDeduplicator::POSSIBLE_DUP_THRESHOLD).to eq(0.45)
    expect(SchoolBell::Calendar::DuplicateMatcher::CANDIDATE_WINDOW_DAYS).to eq(30)
    expect(SchoolBell::Calendar::NoticeDeduplicator::CANDIDATE_WINDOW_DAYS).to eq(30)
    expect(SchoolBell::Calendar::DuplicateMatcher::MAX_CHOICE_OPTIONS).to eq(250)
    expect(SchoolBell::Calendar::NoticeDeduplicator::MAX_CHOICE_OPTIONS).to eq(250)
  end

  it "locks the fallback and matcher threshold constants" do
    expect(SchoolBell::Calendar::DuplicateMatcherFallback::HIGH_OVERLAP).to eq(0.8)
    expect(SchoolBell::Calendar::DuplicateMatcherFallback::MED_OVERLAP).to eq(0.5)
  end

  # #71: the coupled mention caps must stay equal — the store's read-time
  # truncation is the effective system cap, so either side changing alone
  # silently changes behaviour. Literal locks (not alias-vs-alias) so a
  # retune on one side fails here instead of drifting silently.
  it "locks both MAX_MENTIONS caps at the literal 5 and keeps them equal" do
    expect(SchoolBell::Calendar::DuplicateMatcher::MAX_MENTIONS).to eq(5)
    expect(SchoolBell::Store::NoticeStore::MAX_MENTIONS).to eq(5)
    expect(SchoolBell::Calendar::DuplicateMatcher::MAX_MENTIONS)
      .to eq(SchoolBell::Store::NoticeStore::MAX_MENTIONS)
  end

  # #72: pairwise alias equality plus the exact 250 boundary (a smaller
  # reservation, e.g. MAX_CHOICE_OPTIONS - 10, must fail here). The
  # DROP/REVIEW relevance bands are matcher-only by design — the deduper
  # sweep has no relevance-drop/review band (see
  # NoticeDeduplicator::Resolution), so there is deliberately no
  # NoticeDeduplicator alias for them.
  it "keeps every shared alias pairwise equal at the literal boundary values" do
    matcher = SchoolBell::Calendar::DuplicateMatcher
    deduper = SchoolBell::Calendar::NoticeDeduplicator
    fallback = SchoolBell::Calendar::DuplicateMatcherFallback

    expect(matcher::AUTO_MERGE_THRESHOLD).to eq(deduper::AUTO_MERGE_THRESHOLD)
    expect(matcher::POSSIBLE_DUP_THRESHOLD).to eq(deduper::POSSIBLE_DUP_THRESHOLD)
    expect(matcher::CANDIDATE_WINDOW_DAYS).to eq(deduper::CANDIDATE_WINDOW_DAYS)
    expect(matcher::CANDIDATE_WINDOW_DAYS).to eq(fallback::CANDIDATE_WINDOW_DAYS)
    expect(matcher::MAX_CHOICE_OPTIONS).to eq(250)
    expect(deduper::MAX_CHOICE_OPTIONS).to eq(250)
    expect(matcher::MAX_CHOICE_OPTIONS).to eq(deduper::MAX_CHOICE_OPTIONS)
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
      { title: "Swimming Gala Evening", start_date: "2026-11-11", status: "approved" },
      { title: "Gala Evening Swimming", start_date: "2026-11-20", status: "approved" },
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
    matcher = SchoolBell::Calendar::DuplicateMatcher.new(decisions_client: matcher_client, enabled: true)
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
    deduper = SchoolBell::Calendar::NoticeDeduplicator.new(
      repo: repo, decisions_client: deduper_client, logger: double("logger", info: nil, warn: nil)
    )
    expect(deduper.run).to eq({ merged: 0, routine_overlaps: 0, flagged: 0 })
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
