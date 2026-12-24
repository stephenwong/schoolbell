# frozen_string_literal: true

require "spec_helper"
require_relative "../support/notice_store_context"

RSpec.describe SchoolBell::Store::NoticeStore do
  include_context "with a notice store"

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
    created = Time.utc(2026, 5, 1, 12, 0, 0)
    allow(Time).to receive(:now).and_return(created, created + 60)
    seed_immutable_notice
    updated = notices.upsert("fp-immutable-1", { title: "Book Week Updated" })

    expect(updated[:created_at]).to eq(created)
    expect(notices.get("fp-immutable-1")[:created_at]).to eq(created)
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

    it "keeps a newsletter link that another scan saves at the same moment" do
      seed_immutable_notice("fp-a")
      allow(notices).to receive(:list).and_wrap_original do |original, **options|
        original.call(**options).tap { seed_immutable_notice("fp-a", newsletter_sha256: "sha-next") }
      end

      expect(notices.reassign_newsletter_sha256(from_sha256: "sha-orig", to_sha256: "sha-new")).to eq(1)
      expect(notices.get("fp-a")[:newsletter_sha256s]).to eq(%w[sha-new sha-next])
    end

    it "returns 0 and changes nothing for a blank or identical sha pair" do
      seed_immutable_notice("fp-a")

      expect(notices.reassign_newsletter_sha256(from_sha256: "", to_sha256: "sha-new")).to eq(0)
      expect(notices.reassign_newsletter_sha256(from_sha256: "sha-orig", to_sha256: "sha-orig")).to eq(0)
      expect(notices.get("fp-a")[:newsletter_sha256]).to eq("sha-orig")
    end
  end
end
