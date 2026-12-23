# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/notice_store"

RSpec.describe SchoolBell::Store::NoticeStore do
  include_context "fake firestore"
  let(:notices) { described_class.new(client: fake_client, prefix: "custom_") }

  def seed_immutable_notice(fingerprint = "fp-immutable-1", **overrides)
    defaults = {
      title: "Book Week", start_date: "2026-08-17", all_day: true, year_groups: ["K-6"],
      status: "pending", newsletter_sha256: "sha-orig", sync_status: "unsynced", cal_event_id: nil
    }
    notices.upsert(fingerprint, defaults.merge(overrides))
  end

  def approve_notice(fingerprint, cal_event_id:)
    notices.update_sync(fingerprint, status: "approved", cal_event_id: cal_event_id, sync_status: "synced")
  end

  it "reads notices tolerantly even if optional fields are missing or extra fields exist" do
    store["custom_notices"] = { "fp-immutable-1" => { title: "Minimal", unknown_v9_col: 123 } }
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
    seed_immutable_notice
    notices.upsert("fp-2", { title: "Swimming", newsletter_sha256: "sha-other" })

    all = notices.list
    expect(all.map { |n| n[:fingerprint] }).to contain_exactly("fp-immutable-1", "fp-2")

    filtered = notices.list(newsletter_sha256: "sha-orig")
    expect(filtered.map { |n| n[:fingerprint] }).to eq(["fp-immutable-1"])
  end

  it "updates only allowlisted mutable fields in place and keeps fingerprint immutable" do
    seed_immutable_notice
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
    seed_immutable_notice
    approve_notice("fp-immutable-1", cal_event_id: "gcal-123")
    notice = notices.get("fp-immutable-1")

    expect(notice[:status]).to eq("approved")
    expect(notice[:cal_event_id]).to eq("gcal-123")
    expect(notice[:sync_status]).to eq("synced")

    expect { notices.update_sync("missing-fp", status: "approved") }
      .to raise_error(SchoolBell::Store::NotFoundError)
  end

  it "preserves created_at and canonical title when upserting an existing notice" do
    seed_immutable_notice
    first = notices.get("fp-immutable-1")
    updated = notices.upsert("fp-immutable-1", { title: "Book Week Updated" })

    expect(updated[:created_at]).to eq(first[:created_at])
    expect(updated[:title]).to eq("Book Week")
  end

  it "wraps upsert in a Firestore transaction" do
    expect(fake_client).to receive(:transaction).once.and_call_original
    notices.upsert("fp-tx", title: "Assembly", start_date: "2026-05-01")
  end

  describe "expires_at calculation" do
    # Independent documented TTL policy values (not read from production constants).
    seconds_per_day = 86_400
    ttl_days = 180
    min_ttl_days = 30
    let(:now) { Time.utc(2026, 5, 1, 12, 0, 0) }

    before do
      allow(Time).to receive(:now).and_return(now)
    end

    it "anchors expires_at to end_date (or start_date) UTC midnight + 180 days for future dates" do
      from_start = notices.upsert("fp-start", title: "Future Start", start_date: "2026-08-17")
      expect(from_start[:expires_at]).to eq(Time.utc(2026, 8, 17) + (ttl_days * seconds_per_day))

      from_end = notices.upsert("fp-end", title: "Future End", start_date: "2026-08-17", end_date: "2026-08-20")
      expect(from_end[:expires_at]).to eq(Time.utc(2026, 8, 20) + (ttl_days * seconds_per_day))
    end

    it "floors expires_at at now + 30 days for past dates" do
      past = notices.upsert("fp-past", title: "Old Event", start_date: "2020-01-10")
      expect(past[:expires_at]).to eq(now + (min_ttl_days * seconds_per_day))
    end

    it "sets expires_at to now + 180 days for undated (TBD) notices" do
      undated = notices.upsert("fp-tbd", title: "TBD Event", start_date: nil, end_date: nil)
      expect(undated[:expires_at]).to eq(now + (ttl_days * seconds_per_day))
    end

    it "falls back to now + 180 days for invalid date strings" do
      invalid = notices.upsert("fp-invalid-date", title: "Bad Date", start_date: "not-a-date")
      expect(invalid[:expires_at]).to eq(now + (ttl_days * seconds_per_day))
    end

    it "recalculates expires_at on update_fields when dates change" do
      notices.upsert("fp-edit-date", title: "Movable", start_date: "2026-06-01")
      updated = notices.update_fields("fp-edit-date", start_date: "2026-09-10")
      expect(updated[:expires_at]).to eq(Time.utc(2026, 9, 10) + (ttl_days * seconds_per_day))

      updated_end = notices.update_fields("fp-edit-date", end_date: "2026-09-15")
      expect(updated_end[:expires_at]).to eq(Time.utc(2026, 9, 15) + (ttl_days * seconds_per_day))
    end
  end

  it "preserves status, sync_status, and cal_event_id when upserting an existing notice" do
    seed_immutable_notice
    approve_notice("fp-immutable-1", cal_event_id: "gcal-999")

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
    store["custom_notices"] = { "fp-legacy" => { title: "Legacy Notice" } }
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
      approve_notice("fp-enrich", cal_event_id: "gcal-1")
      expect(notices.get("fp-enrich")[:details_updated]).to be(false)

      updated = notices.upsert("fp-enrich", {
                                 title: "Sports Day",
                                 location: "Top Oval"
                               })

      expect(updated[:location]).to eq("Top Oval")
      expect(updated[:details_updated]).to be(true)
    end

    it "does not mark approved notice as details_updated when enrichable fields are blank or unchanged" do
      approve_notice("fp-enrich", cal_event_id: "gcal-1")

      updated = notices.upsert("fp-enrich", {
                                 title: "Sports Day",
                                 location: "Main Oval",
                                 start_time: ""
                               })

      expect(updated[:details_updated]).to be(false)
    end

    it "preserves existing details_updated: true on subsequent re-upsert with no changes" do
      approve_notice("fp-enrich", cal_event_id: "gcal-1")
      notices.upsert("fp-enrich", { title: "Sports Day", location: "Top Oval" })
      expect(notices.get("fp-enrich")[:details_updated]).to be(true)

      again = notices.upsert("fp-enrich", { title: "Sports Day", location: "Top Oval" })
      expect(again[:details_updated]).to be(true)
    end

    it "preserves action_required: true when re-upsert supplies false" do
      notices.upsert("fp-action", { title: "Excursion", start_date: "2026-05-01", action_required: true })
      approve_notice("fp-action", cal_event_id: "gcal-a")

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
      approve_notice("fp-enrich", cal_event_id: "gcal-1")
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
      approve_notice("fp-action-up", cal_event_id: "gcal-a")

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

  describe "edge cases for bulk updates, mentions, and delete rechecks" do
    it "handles empty bulk updates, approved bulk status details flag, and non-string action_required" do
      expect(notices.bulk_update_sync([], status: "skipped")).to eq([])
      notices.upsert("fp-bulk-approved", title: "Bulk", status: "pending")
      updated = notices.bulk_update_sync(["fp-bulk-approved"], status: "approved").first
      expect(updated[:status]).to eq("approved")
      expect(updated[:details_updated]).to be(false)
      expect(notices.upsert("fp-action-bad", title: "Odd", action_required: 42)[:action_required]).to be(false)
    end

    it "ignores non-hash/blank mentions" do
      bad = notices.upsert("fp-mentions-edge", title: "Edge",
                                               mentions: ["not-a-hash", { quote: "   " }, { quote: "Useful" }])
      expect(bad[:mentions].map { |m| m[:quote] }).to eq(["Useful"])
    end

    it "skips missing documents during delete_skipped recheck" do
      notices.upsert("fp-vanish", title: "Vanish", status: "skipped")
      allow(fake_client).to receive(:transaction).and_wrap_original do |original, &block|
        store["custom_notices"].delete("fp-vanish")
        original.call(&block)
      end
      expect(notices.delete_skipped).to eq(0)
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

  describe "#update_fields combined-state date clamp (#20)" do
    it "clears end_date when a start-only update moves start past the stored end and anchors TTL to start" do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 5, 1, 12, 0, 0))
      notices.upsert("fp-range", title: "Fair", start_date: "2026-06-01", end_date: "2026-06-03")
      updated = notices.update_fields("fp-range", start_date: "2026-06-10")

      expect(updated[:start_date]).to eq("2026-06-10")
      expect(updated[:end_date]).to be_nil
      expect(updated[:expires_at]).to eq(Time.utc(2026, 6, 10) + (180 * 86_400))
    end

    it "clears end_date when an end-only update moves end before the stored start" do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 5, 1, 12, 0, 0))
      notices.upsert("fp-range-2", title: "Fair", start_date: "2026-06-01", end_date: "2026-06-03")
      updated = notices.update_fields("fp-range-2", end_date: "2026-05-01")

      expect(updated[:start_date]).to eq("2026-06-01")
      expect(updated[:end_date]).to be_nil
      expect(updated[:expires_at]).to eq(Time.utc(2026, 6, 1) + (180 * 86_400))
    end
  end

  describe "#update_fields action_required text guard (#37)" do
    it "preserves stored action_required text when edit-save submits true" do
      notices.upsert("fp-act-text", title: "Fete", action_required: "Bring costume")
      updated = notices.update_fields("fp-act-text", action_required: true)

      expect(updated[:action_required]).to eq("Bring costume")
    end

    it "clears action_required text when edit-save submits false" do
      notices.upsert("fp-act-text-2", title: "Fete", action_required: "Bring costume")
      updated = notices.update_fields("fp-act-text-2", action_required: false)

      expect(updated[:action_required]).to be(false)
    end

    it "keeps legacy boolean true when edit-save submits true" do
      notices.upsert("fp-act-bool", title: "Fete", action_required: true)
      updated = notices.update_fields("fp-act-bool", action_required: true)

      expect(updated[:action_required]).to be(true)
    end
  end

  describe "calendar-linked dateless TTL (#64)" do
    it "disables expires_at when a linked notice's date is cleared via update_fields" do
      notices.upsert("fp-linked-clear", title: "Fete", start_date: "2026-06-01")
      approve_notice("fp-linked-clear", cal_event_id: "gcal-1")

      cleared = notices.update_fields("fp-linked-clear", start_date: "")

      expect(cleared[:expires_at]).to be_nil
    end

    it "keeps finite expiry for an unlinked dateless notice and dated linked notice" do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 5, 1, 12, 0, 0))
      notices.upsert("fp-unlinked-dateless", title: "TBD")
      expect(notices.get("fp-unlinked-dateless")[:expires_at]).not_to be_nil

      notices.upsert("fp-linked-dated", title: "Fete", start_date: "2026-06-01")
      approve_notice("fp-linked-dated", cal_event_id: "gcal-2")
      expect(notices.get("fp-linked-dated")[:expires_at]).to eq(Time.utc(2026, 6, 1) + (180 * 86_400))
    end

    it "disables expires_at on upsert of a stored linked dateless notice" do
      store["custom_notices"] = {
        "fp-linked-legacy" => { title: "Legacy", status: "approved", cal_event_id: "gcal-9", sync_status: "synced" }
      }

      reupserted = notices.upsert("fp-linked-legacy", title: "Legacy Again")

      expect(reupserted[:expires_at]).to be_nil
    end
  end

  describe "conditional deduper-only writes (#15)" do
    it "skip_if_pending_unlinked skips a pending unlinked notice and returns it" do
      notices.upsert("fp-cond-skip", title: "Dup", status: "pending")
      applied = notices.skip_if_pending_unlinked("fp-cond-skip")

      expect(applied[:status]).to eq("skipped")
      expect(notices.get("fp-cond-skip")[:status]).to eq("skipped")
    end

    it "skip_if_pending_unlinked does not clobber an approved calendar-linked notice" do
      notices.upsert("fp-cond-approved", title: "Real", start_date: "2026-06-01")
      approve_notice("fp-cond-approved", cal_event_id: "gcal-1")

      expect(notices.skip_if_pending_unlinked("fp-cond-approved")).to be_nil
      expect(notices.get("fp-cond-approved")[:status]).to eq("approved")
    end

    it "skip_if_pending_unlinked skips a pending detached notice carrying a stale cal_event_id" do
      notices.upsert("fp-cond-detached", title: "Dup", status: "pending")
      notices.update_sync("fp-cond-detached", cal_event_id: "gcal-stale", sync_status: "detached")

      applied = notices.skip_if_pending_unlinked("fp-cond-detached")

      expect(applied[:status]).to eq("skipped")
      expect(notices.get("fp-cond-detached")[:status]).to eq("skipped")
    end

    it "skip_if_pending_unlinked does not apply to a pending synced calendar-linked notice" do
      notices.upsert("fp-cond-pending-synced", title: "Dup", status: "pending")
      notices.update_sync("fp-cond-pending-synced", cal_event_id: "gcal-1", sync_status: "synced")

      expect(notices.skip_if_pending_unlinked("fp-cond-pending-synced")).to be_nil
      expect(notices.get("fp-cond-pending-synced")[:status]).to eq("pending")
    end

    it "flag_possible_duplicate_if_pending_unlinked flags a pending detached notice but not a pending synced one" do
      notices.upsert("fp-cond-flag-detached", title: "Dup", status: "pending")
      notices.update_sync("fp-cond-flag-detached", cal_event_id: "gcal-stale", sync_status: "detached")
      flagged = notices.flag_possible_duplicate_if_pending_unlinked(
        "fp-cond-flag-detached", target_fingerprint: "fp-t", target_title: "Target"
      )
      expect(flagged[:possible_duplicate_of]).to eq("fp-t")

      notices.upsert("fp-cond-flag-synced", title: "Dup", status: "pending")
      notices.update_sync("fp-cond-flag-synced", cal_event_id: "gcal-2", sync_status: "synced")
      expect(
        notices.flag_possible_duplicate_if_pending_unlinked(
          "fp-cond-flag-synced", target_fingerprint: "fp-t", target_title: "Target"
        )
      ).to be_nil
      expect(notices.get("fp-cond-flag-synced")[:possible_duplicate_of]).to be_nil
    end

    it "skip_if_pending_unlinked does not resurrect a merged notice and returns nil for a missing notice" do
      notices.upsert("fp-cond-target", title: "Target")
      notices.upsert("fp-cond-merged", title: "Dup")
      notices.merge_into("fp-cond-merged", "fp-cond-target")

      expect(notices.skip_if_pending_unlinked("fp-cond-merged")).to be_nil
      expect(notices.get("fp-cond-merged")[:status]).to eq("merged")
      expect(notices.skip_if_pending_unlinked("fp-cond-missing")).to be_nil
    end

    it "flag_possible_duplicate_if_pending_unlinked flags only pending unlinked notices" do
      notices.upsert("fp-cond-flag", title: "Dup", status: "pending")
      flagged = notices.flag_possible_duplicate_if_pending_unlinked(
        "fp-cond-flag", target_fingerprint: "fp-t", target_title: "Target"
      )
      expect(flagged[:possible_duplicate_of]).to eq("fp-t")

      notices.upsert("fp-cond-flag-approved", title: "Real", start_date: "2026-06-01")
      approve_notice("fp-cond-flag-approved", cal_event_id: "gcal-1")
      expect(
        notices.flag_possible_duplicate_if_pending_unlinked(
          "fp-cond-flag-approved", target_fingerprint: "fp-t", target_title: "Target"
        )
      ).to be_nil
      expect(notices.get("fp-cond-flag-approved")[:possible_duplicate_of]).to be_nil
    end
  end

  describe "list paging beyond one page (#94)" do
    it "returns every notice past the 500 cap, filtering merged only after collecting all pages" do
      docs = {}
      (0...600).each do |i|
        docs[format("fp-%04d", i)] = { title: "N#{i}", status: i < 100 ? "merged" : "pending" }
      end
      store["custom_notices"] = docs

      expect(notices.list.size).to eq(500)
      expect(notices.list(include_merged: true).size).to eq(600)
    end
  end

  describe "#flag_possible_duplicate" do
    it "sets possible_duplicate_of and possible_duplicate_title without altering status or sync metadata" do
      seed_immutable_notice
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

  describe "mentions and all_day enrichment" do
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
      expect(updated[:mentions].map { |m| m[:newsletter_sha256] }).to include("sha-1", "sha-2")
      expect(updated[:newsletter_sha256]).to eq("sha-1")
      expect(updated[:details_updated]).to be(true)
    end

    it "adopts incoming newsletter_sha256 on re-upsert when existing value is blank" do
      notices.upsert("fp-blank-sha", { title: "Fair", start_date: "2026-12-03", newsletter_sha256: nil })
      updated = notices.upsert("fp-blank-sha", { title: "Fair", start_date: "2026-12-03", newsletter_sha256: "sha-2" })
      expect(updated[:newsletter_sha256]).to eq("sha-2")
    end
  end

  describe "#bulk_update_sync" do
    it "updates in chunked transactions with a per-chunk existence recheck" do
      20.times do |i|
        notices.upsert("fp-skipmany-#{i}", title: "Pending #{i}", status: "pending")
      end
      ids = (0...20).map { |i| "fp-skipmany-#{i}" }
      expect(fake_client).to receive(:transaction).once.and_call_original

      updated = notices.bulk_update_sync(ids, status: "skipped")
      expect(updated.size).to eq(20)
      expect(updated.map { |n| n[:status] }.uniq).to eq(["skipped"])
    end

    it "raises instead of reporting false success when the transaction fails" do
      2.times { |i| notices.upsert("fp-fail-#{i}", title: "Pending #{i}", status: "pending") }
      allow(fake_client).to receive(:transaction).and_raise(StandardError, "transaction failed")

      expect { notices.bulk_update_sync(%w[fp-fail-0 fp-fail-1], status: "skipped") }
        .to raise_error(StandardError, /transaction failed/)
    end

    it "skips missing documents without aborting the remaining updates (#89)" do
      notices.upsert("fp-bulk-a", title: "A", status: "pending")
      notices.upsert("fp-bulk-b", title: "B", status: "pending")

      updated = notices.bulk_update_sync(%w[fp-bulk-a fp-bulk-missing fp-bulk-b], status: "skipped")

      expect(updated.map { |n| n[:fingerprint] }).to eq(%w[fp-bulk-a fp-bulk-b])
      expect(updated.map { |n| n[:status] }.uniq).to eq(["skipped"])
    end

    it "with expected_status pending preserves non-pending docs and skips only pending (#21)" do
      notices.upsert("fp-exp-pending", title: "Pending", status: "pending")
      notices.upsert("fp-exp-approved", title: "Approved", start_date: "2026-06-01")
      approve_notice("fp-exp-approved", cal_event_id: "gcal-1")
      notices.upsert("fp-exp-target", title: "Target")
      notices.upsert("fp-exp-merged", title: "Merged")
      notices.merge_into("fp-exp-merged", "fp-exp-target")

      updated = notices.bulk_update_sync(
        %w[fp-exp-pending fp-exp-approved fp-exp-merged fp-exp-missing],
        status: "skipped", expected_status: "pending"
      )

      expect(notices.get("fp-exp-pending")[:status]).to eq("skipped")
      expect(notices.get("fp-exp-approved")[:status]).to eq("approved")
      expect(notices.get("fp-exp-merged")[:status]).to eq("merged")
      by_fp = updated.to_h { |n| [n[:fingerprint], n] }
      expect(by_fp.keys).to contain_exactly("fp-exp-pending", "fp-exp-approved", "fp-exp-merged")
      expect(by_fp["fp-exp-approved"][:status]).to eq("approved")
      expect(by_fp["fp-exp-merged"][:status]).to eq("merged")
    end

    it "with expected_status pending still skips a restored pending notice that retains a cal_event_id (#21)" do
      notices.upsert("fp-exp-restored", title: "Restored", status: "pending", cal_event_id: "gcal-old",
                                        sync_status: "detached")

      updated = notices.bulk_update_sync(["fp-exp-restored"], status: "skipped", expected_status: "pending")

      expect(updated.first[:status]).to eq("skipped")
    end

    it "applies explicit details_updated true/false in bulk_update_sync" do
      notices.upsert("fp-bulk-details", title: "Bulk", status: "approved", details_updated: false)
      kept = notices.bulk_update_sync(["fp-bulk-details"], status: "approved", details_updated: true).first
      expect(kept[:details_updated]).to be(true)

      cleared = notices.bulk_update_sync(["fp-bulk-details"], status: "approved",
                                                              details_updated: false).first
      expect(cleared[:details_updated]).to be(false)
    end
  end

  describe "newsletter_sha256s multi-newsletter tracking (BL-027)" do
    it "derives newsletter_sha256s from a legacy primary-only notice" do
      store["custom_notices"] = { "fp-legacy" => { "title" => "Legacy", "newsletter_sha256" => "sha-a" } }

      expect(notices.get("fp-legacy")[:newsletter_sha256s]).to eq(["sha-a"])
    end

    it "merges string-keyed legacy mention SHAs into newsletter_sha256s in order" do
      store["custom_notices"] = {
        "fp-legacy-m" => {
          "title" => "Legacy", "newsletter_sha256" => "sha-a",
          "mentions" => [{ "quote" => "q2", "newsletter_sha256" => "sha-b" }]
        }
      }

      expect(notices.get("fp-legacy-m")[:newsletter_sha256s]).to eq(%w[sha-a sha-b])
    end

    it "retains more than MAX_MENTIONS SHAs and truncates at the separate 20 cap, primary first" do
      seven = (1..7).map { |i| "sha-#{i}" }
      record = SchoolBell::Store::Notice::Normalizer.normalize(
        "fp-cap", { newsletter_sha256: "sha-1", newsletter_sha256s: seven }
      )
      expect(record[:newsletter_sha256s]).to eq(seven)

      many = (1..21).map { |i| "sha-#{i}" }
      capped = SchoolBell::Store::Notice::Normalizer.normalize(
        "fp-cap-21", { newsletter_sha256: "sha-0", newsletter_sha256s: many }
      )
      expect(capped[:newsletter_sha256s].size).to eq(20)
      expect(capped[:newsletter_sha256s].first).to eq("sha-0")
      expect(capped[:newsletter_sha256s].last).to eq("sha-19")
    end

    it "records a second newsletter on re-upsert even when source_quote is identical" do
      notices.upsert("fp-zoo", { title: "Zoo", newsletter_sha256: "sha-a",
                                 source_quote: "Permission forms due Friday." })
      updated = notices.upsert("fp-zoo", { title: "Zoo", newsletter_sha256: "sha-b",
                                           source_quote: "Permission forms due Friday." })

      expect(updated[:newsletter_sha256]).to eq("sha-a")
      expect(updated[:newsletter_sha256s]).to eq(%w[sha-a sha-b])
    end

    it "records a second newsletter on re-upsert when source_quote is blank" do
      notices.upsert("fp-blank", { title: "Zoo", newsletter_sha256: "sha-a", source_quote: "" })
      updated = notices.upsert("fp-blank", { title: "Zoo", newsletter_sha256: "sha-b", source_quote: "" })

      expect(updated[:newsletter_sha256]).to eq("sha-a")
      expect(updated[:newsletter_sha256s]).to eq(%w[sha-a sha-b])
    end

    it "unions newsletter_sha256s on merge_into and merge_batch, keeping the target primary first" do
      notices.upsert("fp-target", { title: "Zoo", newsletter_sha256: "sha-a", source_quote: "q target" })
      notices.upsert("fp-source", { title: "Zoo", newsletter_sha256: "sha-b", source_quote: "q source longer" })
      merged = notices.merge_into("fp-source", "fp-target")
      expect(merged[:newsletter_sha256]).to eq("sha-a")
      expect(merged[:newsletter_sha256s]).to eq(%w[sha-a sha-b])

      notices.upsert("fp-t2", { title: "Fete", newsletter_sha256: "sha-a", source_quote: "fete target" })
      notices.upsert("fp-s1", { title: "Fete", newsletter_sha256: "sha-b", source_quote: "fete one" })
      notices.upsert("fp-s2", { title: "Fete", newsletter_sha256: "sha-c", source_quote: "fete two" })
      batched = notices.merge_batch(%w[fp-s1 fp-s2], "fp-t2")
      expect(batched[:newsletter_sha256]).to eq("sha-a")
      expect(batched[:newsletter_sha256s]).to eq(%w[sha-a sha-b sha-c])
    end

    it "rewrites secondary SHAs and mention SHAs on reassign, deduplicating against existing entries" do
      seed_immutable_notice("fp-secondary", newsletter_sha256: "sha-other",
                                            newsletter_sha256s: %w[sha-other sha-orig],
                                            mentions: [{ quote: "q", newsletter_sha256: "sha-orig" }])
      seed_immutable_notice("fp-dedup", newsletter_sha256: "sha-other",
                                        newsletter_sha256s: %w[sha-other sha-new sha-orig])

      moved = notices.reassign_newsletter_sha256(from_sha256: "sha-orig", to_sha256: "sha-new")

      expect(moved).to eq(2)
      secondary = notices.get("fp-secondary")
      expect(secondary[:newsletter_sha256]).to eq("sha-other")
      expect(secondary[:newsletter_sha256s]).to eq(%w[sha-other sha-new])
      expect(secondary[:mentions].first[:newsletter_sha256]).to eq("sha-new")
      expect(notices.get("fp-dedup")[:newsletter_sha256s]).to eq(%w[sha-other sha-new])
    end
  end

  describe "#reassign_newsletter_sha256" do
    it "moves matching notices (including merged) to another newsletter sha, preserving other fields" do
      seed_immutable_notice("fp-a")
      approve_notice("fp-a", cal_event_id: "gcal-1")
      seed_immutable_notice("fp-merged", status: "merged", merged_into: "fp-a")
      seed_immutable_notice("fp-other", newsletter_sha256: "sha-other")
      expires_before = notices.get("fp-a")[:expires_at]

      moved = notices.reassign_newsletter_sha256(from_sha256: "sha-orig", to_sha256: "sha-new")

      expect(moved).to eq(2)
      moved_notice = notices.get("fp-a")
      expect(moved_notice[:newsletter_sha256]).to eq("sha-new")
      expect(moved_notice[:status]).to eq("approved")
      expect(moved_notice[:cal_event_id]).to eq("gcal-1")
      expect(moved_notice[:expires_at]).to eq(expires_before)
      expect(notices.get("fp-merged")[:newsletter_sha256]).to eq("sha-new")
      expect(notices.get("fp-other")[:newsletter_sha256]).to eq("sha-other")
    end

    it "returns 0 and changes nothing for a blank or identical sha pair" do
      seed_immutable_notice("fp-a")

      expect(notices.reassign_newsletter_sha256(from_sha256: "", to_sha256: "sha-new")).to eq(0)
      expect(notices.reassign_newsletter_sha256(from_sha256: "sha-orig", to_sha256: "sha-orig")).to eq(0)
      expect(notices.get("fp-a")[:newsletter_sha256]).to eq("sha-orig")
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
        current = store.dig("custom_notices", "fp-race")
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
end
