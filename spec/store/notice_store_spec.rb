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

  it "preserves created_at when upserting an existing notice" do
    first = notices.get("fp-immutable-1")
    updated = notices.upsert("fp-immutable-1", { title: "Book Week Updated" })

    expect(updated[:created_at]).to eq(first[:created_at])
    expect(updated[:title]).to eq("Book Week Updated")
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

    expect(reupserted[:title]).to eq("Book Week Re-ingested")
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
    expect(updated[:title]).to eq("Legacy Updated")
    expect(updated[:status]).to eq("pending")
    expect(updated[:sync_status]).to eq("unsynced")
    expect(updated[:cal_event_id]).to be_nil
  end
end
