# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/firestore_repo"

RSpec.describe SchoolBell::Store::NoticeStore do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
  let(:notices) { described_class.new(client: fake_client, prefix: "staging_") }

  before do
    notices.upsert("fp-immutable-1", {
                     title: "Book Week",
                     start_date: "2026-08-17",
                     all_day: true,
                     year_groups: ["K-6"],
                     status: "pending",
                     newsletter_sha256: "sha-orig",
                     sync_status: "unsynced",
                     cal_event_id: nil
                   })
  end

  it "reads notices tolerantly even if optional fields are missing or extra fields exist" do
    store["staging_notices"]["fp-immutable-1"] = { title: "Minimal", unknown_v9_col: 123 }
    notice = notices.get("fp-immutable-1")

    expect(notice[:fingerprint]).to eq("fp-immutable-1")
    expect(notice[:title]).to eq("Minimal")
    expect(notice[:year_groups]).to eq([])
    expect(notice[:all_day]).to be(false)
    expect(notice).not_to have_key(:unknown_v9_col)
  end

  it "returns nil when notice does not exist" do
    expect(notices.get("nonexistent")).to be_nil
  end

  it "lists notices and filters by newsletter_sha256" do
    notices.upsert("fp-2", { title: "Swimming", newsletter_sha256: "sha-other" })

    all = notices.list
    expect(all.map { |n| n[:fingerprint] }).to contain_exactly("fp-immutable-1", "fp-2")

    filtered = notices.list(newsletter_sha256: "sha-orig")
    expect(filtered.map { |n| n[:fingerprint] }).to eq(["fp-immutable-1"])
  end

  it "updates only allowlisted mutable fields in place and keeps fingerprint immutable" do
    updated = notices.update_fields("fp-immutable-1", {
                                      "title" => "Book Week Parade",
                                      "location" => "School Hall",
                                      "action_required" => true,
                                      "deadline" => "2026-08-10",
                                      "status" => "approved",
                                      "cal_event_id" => "hacked-cal-id",
                                      "newsletter_sha256" => "hacked-sha",
                                      "sync_status" => "synced",
                                      "fingerprint" => "hacked-fp"
                                    })

    expect(updated[:fingerprint]).to eq("fp-immutable-1")
    expect(updated[:title]).to eq("Book Week Parade")
    expect(updated[:location]).to eq("School Hall")
    expect(updated[:action_required]).to be(true)
    expect(updated[:deadline]).to eq("2026-08-10")
    expect(updated[:status]).to eq("pending")
    expect(updated[:cal_event_id]).to be_nil
    expect(updated[:newsletter_sha256]).to eq("sha-orig")
    expect(updated[:sync_status]).to eq("unsynced")
  end

  it "raises NotFoundError when updating a nonexistent notice" do
    expect { notices.update_fields("missing-fp", { title: "X" }) }
      .to raise_error(SchoolBell::Store::NotFoundError)
  end

  it "updates sync metadata via explicit update_sync and raises NotFoundError if missing" do
    notices.update_sync("fp-immutable-1", status: "approved", cal_event_id: "gcal-123", sync_status: "synced")
    notice = notices.get("fp-immutable-1")

    expect(notice[:status]).to eq("approved")
    expect(notice[:cal_event_id]).to eq("gcal-123")
    expect(notice[:sync_status]).to eq("synced")

    expect { notices.update_sync("missing-fp", status: "approved") }
      .to raise_error(SchoolBell::Store::NotFoundError)
  end

  it "preserves created_at and canonical title when upserting an existing notice" do
    first = notices.get("fp-immutable-1")
    updated = notices.upsert("fp-immutable-1", { title: "Book Week Updated" })

    expect(updated[:created_at]).to eq(first[:created_at])
    expect(updated[:title]).to eq("Book Week")
  end

  it "wraps upsert in a Firestore transaction" do
    expect(fake_client).to receive(:transaction).once.and_call_original
    notices.upsert("fp-tx", title: "Assembly", start_date: "2026-05-01")
  end

  it "exposes NOTICE_TTL_DAYS on FirestoreRepo" do
    expect(SchoolBell::Store::FirestoreRepo::NOTICE_TTL_DAYS).to eq(180)
  end

  describe "expires_at calculation" do
    let(:now) { Time.utc(2026, 5, 1, 12, 0, 0) }

    before do
      allow(Time).to receive(:now).and_return(now)
    end

    it "anchors expires_at to end_date (or start_date) UTC midnight + 180 days for future dates" do
      from_start = notices.upsert("fp-start", title: "Future Start", start_date: "2026-08-17")
      expect(from_start[:expires_at]).to eq(Time.utc(2026, 8, 17) + (180 * 86_400))

      from_end = notices.upsert("fp-end", title: "Future End", start_date: "2026-08-17", end_date: "2026-08-20")
      expect(from_end[:expires_at]).to eq(Time.utc(2026, 8, 20) + (180 * 86_400))
    end

    it "floors expires_at at now + 30 days for past dates" do
      past = notices.upsert("fp-past", title: "Old Event", start_date: "2020-01-10")
      expect(past[:expires_at]).to eq(now + (30 * 86_400))
    end

    it "sets expires_at to now + 180 days for undated (TBD) notices" do
      undated = notices.upsert("fp-tbd", title: "TBD Event", start_date: nil, end_date: nil)
      expect(undated[:expires_at]).to eq(now + (180 * 86_400))
    end

    it "falls back to now + 180 days for invalid date strings" do
      invalid = notices.upsert("fp-invalid-date", title: "Bad Date", start_date: "not-a-date")
      expect(invalid[:expires_at]).to eq(now + (180 * 86_400))
    end

    it "recalculates expires_at on update_fields when dates change" do
      notices.upsert("fp-edit-date", title: "Movable", start_date: "2026-06-01")
      updated = notices.update_fields("fp-edit-date", start_date: "2026-09-10")
      expect(updated[:expires_at]).to eq(Time.utc(2026, 9, 10) + (180 * 86_400))

      updated_end = notices.update_fields("fp-edit-date", end_date: "2026-09-15")
      expect(updated_end[:expires_at]).to eq(Time.utc(2026, 9, 15) + (180 * 86_400))
    end
  end

  it "preserves status, sync_status, and cal_event_id when upserting an existing notice" do
    notices.update_sync("fp-immutable-1", status: "approved", cal_event_id: "gcal-999", sync_status: "synced")

    reupserted = notices.upsert("fp-immutable-1", {
                                  title: "Book Week Re-ingested",
                                  status: "pending",
                                  sync_status: "unsynced",
                                  cal_event_id: nil
                                })

    expect(reupserted[:title]).to eq("Book Week")
    expect(reupserted[:status]).to eq("approved")
    expect(reupserted[:sync_status]).to eq("synced")
    expect(reupserted[:cal_event_id]).to eq("gcal-999")
  end

  it "defaults status and sync_status for brand-new notices" do
    created = notices.upsert("fp-new-default", title: "Fresh Notice")
    expect(created[:status]).to eq("pending")
    expect(created[:sync_status]).to eq("unsynced")
    expect(created[:cal_event_id]).to be_nil
  end

  it "handles re-upsert of a legacy notice missing status, sync_status, and cal_event_id keys" do
    store["staging_notices"]["fp-legacy"] = { title: "Legacy Notice" }
    updated = notices.upsert("fp-legacy", title: "Legacy Updated", status: "pending", sync_status: "unsynced")
    expect(updated[:title]).to eq("Legacy Notice")
    expect(updated[:status]).to eq("pending")
    expect(updated[:sync_status]).to eq("unsynced")
    expect(updated[:cal_event_id]).to be_nil
  end

  it "normalizes details_updated, possible_duplicate_of, and possible_duplicate_title" do
    notice = notices.upsert("fp-dup", {
                              title: "Athletics Carnival",
                              possible_duplicate_of: "fp-immutable-1",
                              possible_duplicate_title: "Book Week",
                              details_updated: true
                            })
    expect(notice[:details_updated]).to be(true)
    expect(notice[:possible_duplicate_of]).to eq("fp-immutable-1")
    expect(notice[:possible_duplicate_title]).to eq("Book Week")

    plain = notices.upsert("fp-plain", title: "Plain Event")
    expect(plain[:details_updated]).to be(false)
    expect(plain[:possible_duplicate_of]).to be_nil
    expect(plain[:possible_duplicate_title]).to be_nil
  end

  describe "re-upsert enrichment" do
    before do
      notices.upsert("fp-enrich", {
                       title: "Sports Day",
                       start_date: "2026-09-10",
                       start_time: "09:00",
                       end_time: "15:00",
                       location: "Main Oval",
                       action_required: true,
                       deadline: "2026-09-01",
                       status: "pending"
                     })
    end

    it "preserves existing enrichable fields when incoming values are nil or blank" do
      updated = notices.upsert("fp-enrich", {
                                 title: "Sports Day",
                                 start_time: nil,
                                 end_time: "",
                                 location: "   ",
                                 action_required: nil,
                                 deadline: ""
                               })

      expect(updated[:start_time]).to eq("09:00")
      expect(updated[:end_time]).to eq("15:00")
      expect(updated[:location]).to eq("Main Oval")
      expect(updated[:action_required]).to be(true)
      expect(updated[:deadline]).to eq("2026-09-01")
    end

    it "marks approved notice as details_updated when an enrichable field changes" do
      notices.update_sync("fp-enrich", status: "approved", cal_event_id: "gcal-1", sync_status: "synced")
      expect(notices.get("fp-enrich")[:details_updated]).to be(false)

      updated = notices.upsert("fp-enrich", {
                                 title: "Sports Day",
                                 location: "Top Oval"
                               })

      expect(updated[:location]).to eq("Top Oval")
      expect(updated[:details_updated]).to be(true)
    end

    it "does not mark approved notice as details_updated when enrichable fields are blank or unchanged" do
      notices.update_sync("fp-enrich", status: "approved", cal_event_id: "gcal-1", sync_status: "synced")

      updated = notices.upsert("fp-enrich", {
                                 title: "Sports Day",
                                 location: "Main Oval",
                                 start_time: ""
                               })

      expect(updated[:details_updated]).to be(false)
    end

    it "preserves existing details_updated: true on subsequent re-upsert with no changes" do
      notices.update_sync("fp-enrich", status: "approved", cal_event_id: "gcal-1", sync_status: "synced")
      notices.upsert("fp-enrich", { title: "Sports Day", location: "Top Oval" })
      expect(notices.get("fp-enrich")[:details_updated]).to be(true)

      again = notices.upsert("fp-enrich", { title: "Sports Day", location: "Top Oval" })
      expect(again[:details_updated]).to be(true)
    end

    it "preserves action_required: true when re-upsert supplies false" do
      notices.upsert("fp-action", { title: "Excursion", start_date: "2026-05-01", action_required: true })
      notices.update_sync("fp-action", status: "approved", cal_event_id: "gcal-a", sync_status: "synced")

      updated = notices.upsert("fp-action", { title: "Excursion", start_date: "2026-05-01", action_required: false })

      expect(updated[:action_required]).to be(true)
      expect(updated[:details_updated]).to be(false)
    end

    it "does not mark pending notice as details_updated when an enrichable field changes" do
      updated = notices.upsert("fp-enrich", {
                                 title: "Sports Day",
                                 location: "Top Oval"
                               })

      expect(updated[:location]).to eq("Top Oval")
      expect(updated[:details_updated]).to be(false)
    end

    it "clears details_updated on update_sync when status is approved unless explicitly passed" do
      notices.update_sync("fp-enrich", status: "approved", cal_event_id: "gcal-1", sync_status: "synced")
      notices.upsert("fp-enrich", { title: "Sports Day", location: "Top Oval" })
      expect(notices.get("fp-enrich")[:details_updated]).to be(true)

      kept = notices.update_sync("fp-enrich", status: "approved", details_updated: true)
      expect(kept[:details_updated]).to be(true)

      cleared = notices.update_sync("fp-enrich", status: "approved", sync_status: "synced")
      expect(cleared[:details_updated]).to be(false)
    end
  end

  describe "canonical field preservation and action_required normalization" do
    it "preserves string action_required values and legacy booleans" do
      string_notice = notices.upsert("fp-action-str", { title: "Excursion", action_required: "Bring costume" })
      expect(string_notice[:action_required]).to eq("Bring costume")
      expect(notices.get("fp-action-str")[:action_required]).to eq("Bring costume")

      blank_notice = notices.upsert("fp-action-blank", { title: "Assembly", action_required: "   " })
      expect(blank_notice[:action_required]).to be(false)
      legacy_notice = notices.upsert("fp-action-legacy", { title: "Legacy", action_required: true })
      expect(legacy_notice[:action_required]).to be(true)
    end

    it "preserves canonical title/start_date/year_groups/end_date on sparse re-mention and marks actual changes" do
      notices.upsert("fp-sparse", {
                       title: "Cross Country Carnival",
                       start_date: "2026-08-21",
                       end_date: "2026-08-22",
                       year_groups: ["Year 3", "Year 4"],
                       location: "Main Oval",
                       status: "approved",
                       cal_event_id: "gcal-1",
                       sync_status: "synced"
                     })

      updated = notices.upsert("fp-sparse", {
                                 title: "Annual Cross Country Carnival",
                                 start_date: "2026-08-21",
                                 end_date: nil,
                                 year_groups: []
                               })
      expect(updated[:title]).to eq("Cross Country Carnival")
      expect(updated[:start_date]).to eq("2026-08-21")
      expect(updated[:end_date]).to eq("2026-08-22")
      expect(updated[:year_groups]).to eq(["Year 3", "Year 4"])
      expect(updated[:location]).to eq("Main Oval")
      expect(updated[:details_updated]).to be(false)

      unioned = notices.upsert("fp-sparse", {
                                 title: "Cross Country Carnival",
                                 start_date: "2026-08-21",
                                 year_groups: ["Year 4", "Year 5"]
                               })
      expect(unioned[:year_groups]).to eq(["Year 3", "Year 4", "Year 5"])
      expect(unioned[:details_updated]).to be(true)

      added_end = notices.upsert("fp-sparse-blank-end", {
                                   title: "Excursion",
                                   start_date: "2026-09-01",
                                   status: "approved",
                                   cal_event_id: "gcal-2",
                                   sync_status: "synced"
                                 })
      expect(added_end[:end_date]).to be_nil
      richer = notices.upsert("fp-sparse-blank-end", {
                                title: "Excursion",
                                start_date: "2026-09-01",
                                end_date: "2026-09-02"
                              })
      expect(richer[:end_date]).to eq("2026-09-02")
      expect(richer[:details_updated]).to be(true)
    end

    it "does not downgrade a stored action_required string when legacy true is re-upserted" do
      notices.upsert("fp-action-downgrade", {
                       title: "Excursion", start_date: "2026-05-01",
                       action_required: "Return permission slip", status: "approved",
                       cal_event_id: "gcal-1", sync_status: "synced"
                     })
      updated = notices.upsert("fp-action-downgrade", {
                                 title: "Excursion", start_date: "2026-05-01", action_required: true
                               })
      expect(updated[:action_required]).to eq("Return permission slip")
      expect(updated[:details_updated]).to be(false)
    end

    it "upgrades legacy action_required true to a richer string while ignoring false" do
      notices.upsert("fp-action-up", { title: "Excursion", start_date: "2026-05-01", action_required: true })
      notices.update_sync("fp-action-up", status: "approved", cal_event_id: "gcal-a", sync_status: "synced")

      kept = notices.upsert("fp-action-up", { title: "Excursion", start_date: "2026-05-01",
                                              action_required: false })
      expect(kept[:action_required]).to be(true)
      expect(kept[:details_updated]).to be(false)

      upgraded = notices.upsert("fp-action-up", { title: "Excursion", start_date: "2026-05-01",
                                                  action_required: "Return permission slip" })
      expect(upgraded[:action_required]).to eq("Return permission slip")
      expect(upgraded[:details_updated]).to be(true)
    end

    it "preserves the longer stored source_quote when re-upserting a shorter or blank quote" do
      long = "Cross Country Carnival starts at 9:30am on the main oval."
      notices.upsert("fp-quote", { title: "Cross Country Carnival", start_date: "2026-08-21", source_quote: long })

      shorter = notices.upsert("fp-quote", { title: "Cross Country Carnival", start_date: "2026-08-21",
                                             source_quote: "Carnival 9:30am" })
      expect(shorter[:source_quote]).to eq(long)
      blank = notices.upsert("fp-quote", { title: "Cross Country Carnival", start_date: "2026-08-21",
                                           source_quote: "" })
      expect(blank[:source_quote]).to eq(long)
    end
  end

  describe "edge cases for bulk updates, self-merge, cycles, and mentions" do
    it "handles empty bulk updates, approved bulk status details flag, and non-string action_required" do
      expect(notices.bulk_update_sync([], status: "skipped")).to eq([])
      notices.upsert("fp-bulk-approved", title: "Bulk", status: "pending")
      updated = notices.bulk_update_sync(["fp-bulk-approved"], status: "approved").first
      expect(updated[:status]).to eq("approved")
      expect(updated[:details_updated]).to be(false)
      expect(notices.upsert("fp-action-bad", title: "Odd", action_required: 42)[:action_required]).to be(false)
    end

    it "rejects self-merges and cycle/namespace batch preflights" do
      notices.upsert("fp-cycle-a", title: "A")
      notices.upsert("fp-cycle-b", title: "B", status: "merged", merged_into: "fp-cycle-a")
      expect { notices.merge_into("fp-immutable-1", "fp-immutable-1") }
        .to raise_error(ArgumentError, /itself/)
      expect { notices.merge_batch(["fp-cycle-a"], "fp-cycle-b") }
        .to raise_error(ArgumentError, /cycle/)
    end

    it "ignores non-hash/blank mentions and adopts a non-blank quote over a blank target quote" do
      bad = notices.upsert("fp-mentions-edge", title: "Edge",
                                               mentions: ["not-a-hash", { quote: "   " }, { quote: "Useful" }])
      expect(bad[:mentions].map { |m| m[:quote] }).to eq(["Useful"])

      notices.upsert("fp-quote-target", title: "Target", source_quote: "")
      notices.upsert("fp-quote-source", title: "Source", source_quote: "Source quote")
      merged = notices.merge_into("fp-quote-source", "fp-quote-target")
      expect(merged[:source_quote]).to eq("Source quote")
    end

    it "skips missing documents during delete_skipped recheck" do
      notices.upsert("fp-vanish", title: "Vanish", status: "skipped")
      allow(fake_client).to receive(:transaction).and_wrap_original do |original, &block|
        store["staging_notices"].delete("fp-vanish")
        original.call(&block)
      end
      expect(notices.delete_skipped).to eq(0)
    end
  end

  describe "#merge_into" do
    it "enriches target with blank enrichable fields, unions year_groups, and skips source in a transaction" do
      notices.upsert("fp-target", {
                       title: "Book Fair",
                       start_date: "2026-08-20",
                       location: "Library",
                       start_time: "",
                       year_groups: ["Kindy", "Year 1"],
                       status: "approved",
                       cal_event_id: "gcal-target",
                       sync_status: "synced"
                     })
      notices.upsert("fp-source", {
                       title: "Annual Book Fair",
                       start_date: "2026-08-20",
                       start_time: "08:30",
                       end_time: "15:00",
                       location: "School Hall",
                       action_required: true,
                       deadline: "2026-08-18",
                       year_groups: ["Year 1", "Year 2"],
                       possible_duplicate_of: "fp-target",
                       possible_duplicate_title: "Book Fair"
                     })

      expect(fake_client).to receive(:transaction).once.and_call_original
      merged = notices.merge_into("fp-source", "fp-target")

      expect(merged[:fingerprint]).to eq("fp-target")
      expect(merged[:location]).to eq("Library")
      expect(merged[:start_time]).to eq("08:30")
      expect(merged[:end_time]).to eq("15:00")
      expect(merged[:action_required]).to be(true)
      expect(merged[:deadline]).to eq("2026-08-18")
      expect(merged[:year_groups]).to eq(["Kindy", "Year 1", "Year 2"])
      expect(merged[:details_updated]).to be(true)

      source = notices.get("fp-source")
      expect(source[:status]).to eq("merged")
      expect(source[:merged_into]).to eq("fp-target")
      expect(source[:possible_duplicate_of]).to be_nil
      expect(source[:possible_duplicate_title]).to be_nil
    end

    it "follows merged_into chain when target is already merged and clears reciprocal duplicate flag" do
      notices.upsert("fp-root", title: "Book Fair Root", year_groups: ["K-6"],
                                possible_duplicate_of: "fp-source", possible_duplicate_title: "Source Fair")
      notices.upsert("fp-mid", title: "Book Fair Mid", status: "merged",
                               merged_into: "fp-root", year_groups: ["Year 1"])
      notices.upsert("fp-source", title: "Source Fair", location: "Hall", year_groups: ["Year 2"])

      merged = notices.merge_into("fp-source", "fp-mid")

      expect(merged[:fingerprint]).to eq("fp-root")
      expect(merged[:location]).to eq("Hall")
      expect(merged[:year_groups]).to eq(["K-6", "Year 2"])
      expect(merged[:possible_duplicate_of]).to be_nil
      expect(merged[:possible_duplicate_title]).to be_nil
      expect(notices.get("fp-source")[:status]).to eq("merged")
      expect(notices.get("fp-source")[:merged_into]).to eq("fp-root")
    end

    it "excludes merged notices from #list by default and includes them when include_merged: true" do
      notices.upsert("fp-active", title: "Active Event")
      notices.upsert("fp-old", title: "Old Duplicate")
      notices.merge_into("fp-old", "fp-active")

      expect(notices.list.map { |n| n[:fingerprint] }).not_to include("fp-old")
      expect(notices.list(include_merged: true).map { |n| n[:fingerprint] }).to include("fp-old")
    end

    it "copies non-blank string action_required from source when target lacks one" do
      notices.upsert("fp-target", {
                       title: "Excursion", start_date: "2026-08-20", status: "approved",
                       cal_event_id: "gcal-t", sync_status: "synced"
                     })
      notices.upsert("fp-source", {
                       title: "Excursion", start_date: "2026-08-20", action_required: "Return permission slip"
                     })

      merged = notices.merge_into("fp-source", "fp-target")
      expect(merged[:action_required]).to eq("Return permission slip")
      expect(merged[:details_updated]).to be(true)
    end

    it "refuses to merge an approved or calendar-linked source so its calendar event is not orphaned" do
      notices.upsert("fp-target", { title: "Pending Target", status: "pending" })
      notices.upsert("fp-approved-src", {
                       title: "Approved Source", status: "approved", cal_event_id: "gcal-1", sync_status: "synced"
                     })
      notices.upsert("fp-pending-linked", {
                       title: "Linked Pending", status: "pending", cal_event_id: "gcal-2", sync_status: "synced"
                     })

      expect { notices.merge_into("fp-approved-src", "fp-target") }
        .to raise_error(ArgumentError, /Google Calendar/)
      expect { notices.merge_into("fp-pending-linked", "fp-target") }
        .to raise_error(ArgumentError, /Google Calendar/)
      expect(notices.get("fp-approved-src")[:status]).to eq("approved")
      expect(notices.get("fp-pending-linked")[:status]).to eq("pending")
    end

    it "allows merging pending sources into an approved target" do
      notices.upsert("fp-approved-target", {
                       title: "Approved Target", status: "approved", cal_event_id: "gcal-1", sync_status: "synced"
                     })
      notices.upsert("fp-pending-src", { title: "Pending Source", location: "Hall" })

      merged = notices.merge_into("fp-pending-src", "fp-approved-target")
      expect(merged[:location]).to eq("Hall")
      expect(merged[:cal_event_id]).to eq("gcal-1")
      expect(notices.get("fp-pending-src")[:status]).to eq("merged")
    end

    it "does not set details_updated if target is pending or no enrichable field changed" do
      notices.upsert("fp-target", {
                       title: "Assembly",
                       start_time: "09:00",
                       year_groups: ["K-6"],
                       status: "pending"
                     })
      notices.upsert("fp-source", {
                       title: "School Assembly",
                       start_time: "09:30",
                       end_time: "10:00",
                       year_groups: ["K-6"]
                     })

      merged = notices.merge_into("fp-source", "fp-target")
      expect(merged[:end_time]).to eq("10:00")
      expect(merged[:details_updated]).to be(false)
    end

    it "raises NotFoundError if source or target does not exist" do
      notices.upsert("fp-exists", title: "Existing")

      expect { notices.merge_into("missing", "fp-exists") }
        .to raise_error(SchoolBell::Store::NotFoundError)
      expect { notices.merge_into("fp-exists", "missing") }
        .to raise_error(SchoolBell::Store::NotFoundError)
    end
  end

  describe "category and likely_routine fields" do
    it "normalizes and preserves category across blank re-upserts" do
      created = notices.upsert("fp-cat", title: "Walkathon", category: "sport", likely_routine: true)
      expect(created[:category]).to eq("sport")
      expect(created[:likely_routine]).to be(true)

      updated = notices.upsert("fp-cat", title: "Walkathon", category: nil, likely_routine: false)
      expect(updated[:category]).to eq("sport")
      expect(updated[:likely_routine]).to be(false)
    end
  end

  describe "#flag_possible_duplicate" do
    it "sets possible_duplicate_of and possible_duplicate_title without altering status or sync metadata" do
      notices.update_sync("fp-immutable-1", status: "pending", sync_status: "unsynced")
      flagged = notices.flag_possible_duplicate(
        "fp-immutable-1", target_fingerprint: "fp-target-1", target_title: "Book Week Parade"
      )

      expect(flagged[:status]).to eq("pending")
      expect(flagged[:sync_status]).to eq("unsynced")
      expect(flagged[:possible_duplicate_of]).to eq("fp-target-1")
      expect(flagged[:possible_duplicate_title]).to eq("Book Week Parade")
    end
  end

  describe "lossless mentions and merge enhancements" do
    it "normalizes mentions capped at 5 entries and deduplicated by normalized quote" do
      raw_mentions = [
        { quote: "Book Fair in Hall", section_name: "Dates", newsletter_sha256: "sha-1" },
        { quote: "  book fair   in hall ", section_name: "Body", newsletter_sha256: "sha-2" },
        { quote: "Quote 2", section_name: "S2", newsletter_sha256: "sha-1" },
        { quote: "Quote 3", section_name: "S3", newsletter_sha256: "sha-1" },
        { quote: "Quote 4", section_name: "S4", newsletter_sha256: "sha-1" },
        { quote: "Quote 5", section_name: "S5", newsletter_sha256: "sha-1" },
        { quote: "Quote 6", section_name: "S6", newsletter_sha256: "sha-1" }
      ]

      notice = notices.upsert("fp-mentions", title: "Book Fair", mentions: raw_mentions)
      expect(notice[:mentions].size).to eq(5)
      expect(notice[:mentions].map { |m| m[:quote] }).to eq([
                                                              "Book Fair in Hall",
                                                              "Quote 2",
                                                              "Quote 3",
                                                              "Quote 4",
                                                              "Quote 5"
                                                            ])
    end

    it "clears all_day when incoming start_time arrives on upsert and keeps longer source_quote" do
      notices.upsert("fp-allday", {
                       title: "Carols Night",
                       start_date: "2026-12-03",
                       all_day: true,
                       source_quote: "Carols Night",
                       section_name: nil,
                       newsletter_sha256: "sha-1",
                       status: "approved",
                       cal_event_id: "gcal-1",
                       sync_status: "synced"
                     })

      updated = notices.upsert("fp-allday", {
                                 title: "Carols Night",
                                 start_date: "2026-12-03",
                                 start_time: "18:00",
                                 source_quote: "Carols Night starts at 6:00pm on the main oval.",
                                 section_name: "Upcoming Events",
                                 newsletter_sha256: "sha-2"
                               })

      expect(updated[:all_day]).to be(false)
      expect(updated[:start_time]).to eq("18:00")
      expect(updated[:section_name]).to eq("Upcoming Events")
      expect(updated[:source_quote]).to eq("Carols Night starts at 6:00pm on the main oval.")
      expect(updated[:mentions].map { |m| m[:quote] }).to include(
        "Carols Night",
        "Carols Night starts at 6:00pm on the main oval."
      )
      expect(updated[:details_updated]).to be(true)
    end

    it "clears all_day, enriches section_name, keeps longer quote, and merges mentions in #merge_into" do
      notices.upsert("fp-t", {
                       title: "Assembly",
                       start_date: "2026-10-12",
                       all_day: true,
                       source_quote: "Assembly Monday",
                       section_name: "",
                       newsletter_sha256: "sha-1",
                       status: "approved",
                       cal_event_id: "gcal-t",
                       sync_status: "synced"
                     })
      notices.upsert("fp-s", {
                       title: "Whole School Assembly",
                       start_date: "2026-10-12",
                       start_time: "09:15",
                       source_quote: "Whole School Assembly on Monday at 9:15am in the hall.",
                       section_name: "Dates to Remember",
                       newsletter_sha256: "sha-2"
                     })

      merged = notices.merge_into("fp-s", "fp-t")
      expect(merged[:all_day]).to be(false)
      expect(merged[:start_time]).to eq("09:15")
      expect(merged[:section_name]).to eq("Dates to Remember")
      expect(merged[:source_quote]).to eq("Whole School Assembly on Monday at 9:15am in the hall.")
      expect(merged[:mentions].map { |m| m[:quote] }).to contain_exactly(
        "Assembly Monday",
        "Whole School Assembly on Monday at 9:15am in the hall."
      )
      expect(merged[:details_updated]).to be(true)
    end
  end

  describe "#merge_batch" do
    it "merges multiple sources into target and applies mutable field overrides" do
      notices.upsert("fp-target", title: "Mass", start_date: "2026-12-10", year_groups: ["K-6"])
      notices.upsert("fp-src-1", title: "End of Year Mass", start_time: "09:30", location: "Hall",
                                 year_groups: ["Year 1"])
      notices.upsert("fp-src-2", title: "School Mass", end_time: "10:30", year_groups: ["Year 2"])

      merged = notices.merge_batch(
        %w[fp-src-1 fp-src-2 fp-target],
        "fp-target",
        field_overrides: { title: "End of Year Mass - Whole School", location: "School Hall" }
      )

      expect(merged[:fingerprint]).to eq("fp-target")
      expect(merged[:title]).to eq("End of Year Mass - Whole School")
      expect(merged[:location]).to eq("School Hall")
      expect(merged[:start_time]).to eq("09:30")
      expect(merged[:end_time]).to eq("10:30")
      expect(merged[:year_groups]).to eq(["K-6", "Year 1", "Year 2"])
      expect(notices.get("fp-src-1")[:status]).to eq("merged")
      expect(notices.get("fp-src-2")[:status]).to eq("merged")
    end
  end

  describe "#merge_batch preflight" do
    it "names the missing source and commits no partial merges" do
      notices.upsert("fp-target", title: "Target")
      notices.upsert("fp-a", title: "Source A")

      expect { notices.merge_batch(%w[fp-a fp-missing], "fp-target") }
        .to raise_error(SchoolBell::Store::NotFoundError, /Source notice fp-missing not found/)
      expect(notices.get("fp-a")[:status]).to eq("pending")
      expect(notices.get("fp-target")[:title]).to eq("Target")
    end

    it "names a missing target before merging any source" do
      notices.upsert("fp-a", title: "Source A")

      expect { notices.merge_batch(["fp-a"], "fp-missing-target") }
        .to raise_error(SchoolBell::Store::NotFoundError, /Target notice fp-missing-target not found/)
      expect(notices.get("fp-a")[:status]).to eq("pending")
    end

    it "refuses a batch containing an approved or calendar-linked source before merging earlier sources" do
      notices.upsert("fp-target", title: "Target")
      notices.upsert("fp-a", title: "Source A")
      notices.upsert("fp-approved", title: "Approved", status: "approved", sync_status: "synced",
                                    cal_event_id: "gcal-1")

      expect { notices.merge_batch(%w[fp-a fp-approved], "fp-target") }
        .to raise_error(ArgumentError, /Google Calendar/)
      expect(notices.get("fp-a")[:status]).to eq("pending")
    end
  end

  describe "#delete and #delete_skipped" do
    it "deletes a skipped notice and refuses to delete non-skipped or missing notices" do
      notices.upsert("fp-skip", title: "Bogus", status: "skipped")
      notices.upsert("fp-approved", title: "Real", status: "approved", cal_event_id: "gcal-1")

      expect { notices.delete("fp-missing") }.to raise_error(SchoolBell::Store::NotFoundError)
      expect { notices.delete("fp-approved") }.to raise_error(ArgumentError, /skipped/)
      expect(notices.get("fp-approved")).not_to be_nil

      expect(notices.delete("fp-skip")).to be(true)
      expect(notices.get("fp-skip")).to be_nil
    end

    it "deletes all skipped notices and returns the deleted count" do
      notices.upsert("fp-skip-1", title: "Skip 1", status: "skipped")
      notices.upsert("fp-skip-2", title: "Skip 2", status: "skipped")
      notices.upsert("fp-keep", title: "Keep", status: "pending")

      expect(notices.delete_skipped).to eq(2)
      expect(notices.get("fp-skip-1")).to be_nil
      expect(notices.get("fp-skip-2")).to be_nil
      expect(notices.get("fp-keep")).not_to be_nil
    end

    it "deletes skipped notices in chunked transactions rather than one transaction per document" do
      5.times { |i| notices.upsert("fp-bulk-#{i}", title: "Skip #{i}", status: "skipped") }
      expect(fake_client).to receive(:transaction).once.and_call_original

      expect(notices.delete_skipped).to eq(5)
      5.times { |i| expect(notices.get("fp-bulk-#{i}")).to be_nil }
    end

    it "logs bulk sync updates via Firestore batches in chunks" do
      20.times do |i|
        notices.upsert("fp-skipmany-#{i}", title: "Pending #{i}", status: "pending")
      end
      ids = (0...20).map { |i| "fp-skipmany-#{i}" }
      expect(fake_client).to receive(:batch).once.and_call_original

      updated = notices.bulk_update_sync(ids, status: "skipped")
      expect(updated.size).to eq(20)
      expect(updated.map { |n| n[:status] }.uniq).to eq(["skipped"])
    end

    it "uses the Firestore block batch API and raises instead of reporting false success on commit failure" do
      2.times { |i| notices.upsert("fp-fail-#{i}", title: "Pending #{i}", status: "pending") }
      failing_batch = FakeFirestore::Batch.new(store)
      allow(failing_batch).to receive(:update)
      allow(failing_batch).to receive(:commit).and_raise(StandardError, "batch failed")
      allow(fake_client).to receive(:batch) do |&block|
        block.call(failing_batch)
        failing_batch.commit
      end

      expect { notices.bulk_update_sync(%w[fp-fail-0 fp-fail-1], status: "skipped") }
        .to raise_error(StandardError, /batch failed/)
    end

    it "applies explicit details_updated true/false in bulk_update_sync" do
      notices.upsert("fp-bulk-details", title: "Bulk", status: "approved", details_updated: false)
      kept = notices.bulk_update_sync(["fp-bulk-details"], status: "approved", details_updated: true).first
      expect(kept[:details_updated]).to be(true)

      cleared = notices.bulk_update_sync(["fp-bulk-details"], status: "approved",
                                                              details_updated: false).first
      expect(cleared[:details_updated]).to be(false)
    end

    it "does not double-count deleted docs when the transaction block is retried" do
      2.times { |i| notices.upsert("fp-retry-#{i}", title: "Retry #{i}", status: "skipped") }
      attempts = 0
      allow(fake_client).to receive(:transaction).and_wrap_original do |original, &block|
        attempts += 1
        if attempts == 1
          discarded_tx = FakeFirestore::Tx.new
          allow(discarded_tx).to receive(:delete)
          block.call(discarded_tx)
        end
        original.call(&block)
      end

      expect(notices.delete_skipped).to eq(2)
    end

    it "skips deletion when a skipped notice is restored between query snapshot and transaction recheck" do
      notices.upsert("fp-race", title: "Race", status: "skipped")
      allow(fake_client).to receive(:transaction).and_wrap_original do |original, &block|
        current = store.dig("staging_notices", "fp-race")
        current[:status] = "pending" if current
        original.call(&block)
      end

      expect(notices.delete_skipped).to eq(0)
      expect(notices.get("fp-race")[:status]).to eq("pending")
    end

    it "refuses to delete a skipped notice still linked to Google Calendar" do
      notices.upsert("fp-linked", title: "Synced", status: "skipped", sync_status: "synced", cal_event_id: "gcal-1")
      notices.upsert("fp-detached", title: "Detached", status: "skipped", sync_status: "detached",
                                    cal_event_id: "gcal-old")

      expect { notices.delete("fp-linked") }.to raise_error(ArgumentError, /Google Calendar/)
      expect(notices.get("fp-linked")).not_to be_nil
      expect(notices.delete("fp-detached")).to be(true)
      expect(notices.get("fp-detached")).to be_nil
    end

    it "preserves calendar-linked skipped notices in delete_skipped and returns actual deleted count" do
      notices.upsert("fp-plain", title: "Plain", status: "skipped")
      notices.upsert("fp-linked", title: "Linked", status: "skipped", sync_status: "synced", cal_event_id: "gcal-1")
      notices.upsert("fp-detached", title: "Detached", status: "skipped", sync_status: "detached",
                                    cal_event_id: "gcal-old")

      expect(notices.delete_skipped).to eq(2)
      expect(notices.get("fp-plain")).to be_nil
      expect(notices.get("fp-detached")).to be_nil
      expect(notices.get("fp-linked")).not_to be_nil
    end
  end

  describe "FirestoreRepo delegations" do
    let(:repo) { SchoolBell::Store::FirestoreRepo.new(client: fake_client, prefix: "staging_") }

    it "delegates merge_notices_batch, delete_notice, and delete_skipped_notices" do
      repo.upsert_notice("fp-t", title: "T", start_date: "2026-12-01")
      repo.upsert_notice("fp-s", title: "S", start_date: "2026-12-01", location: "Hall")
      merged = repo.merge_notices_batch(["fp-s"], "fp-t", field_overrides: { title: "Merged T" })
      expect(merged[:title]).to eq("Merged T")

      repo.upsert_notice("fp-d1", title: "D1", status: "skipped")
      repo.upsert_notice("fp-d2", title: "D2", status: "skipped")
      expect(repo.delete_notice("fp-d1")).to be(true)
      expect(repo.delete_skipped_notices).to eq(1)
    end
  end
end
