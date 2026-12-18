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
end
