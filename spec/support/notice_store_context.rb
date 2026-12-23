# frozen_string_literal: true

require_relative "fake_firestore_context"
require_relative "../../lib/store/notice_store"

RSpec.shared_context "with a notice store" do
  include_context "fake firestore"
  let(:notices) { SchoolBell::Store::NoticeStore.new(client: fake_client, prefix: "custom_") }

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
end
