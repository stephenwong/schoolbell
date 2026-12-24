# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_store_context"

RSpec.describe SchoolBell::Store::NoticeStore, "calendar sync and deletes" do
  include_context "with a notice store"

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

  describe "#bulk_update_sync" do
    it "updates more than 500 events in transactions of at most 500" do
      ids = (0..500).map { |i| "fp-skipmany-#{i}" }
      store["custom_notices"] = ids.to_h { |id| [id, { title: id, status: "pending" }] }
      expect(fake_client).to receive(:transaction).twice.and_call_original

      updated = notices.bulk_update_sync(ids, status: "skipped")
      expect(updated.size).to eq(501)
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

    it "clears Possible duplicate on the events that pointed to a deleted one" do
      %w[fp-one fp-two fp-kept].each { |id| notices.upsert(id, title: id, status: "skipped") }
      { "fp-a" => "fp-one", "fp-b" => "fp-two", "fp-c" => "fp-kept" }.each do |id, other|
        notices.upsert(id, title: id, possible_duplicate_of: other, possible_duplicate_title: other)
      end
      duplicate_of = ->(id) { notices.get(id).values_at(:possible_duplicate_of, :possible_duplicate_title) }

      notices.delete("fp-one")
      expect(%w[fp-a fp-b].map(&duplicate_of)).to eq([[nil, nil], %w[fp-two fp-two]])
      notices.delete_skipped(fingerprints: ["fp-two"])
      expect(%w[fp-b fp-c].map(&duplicate_of)).to eq([[nil, nil], %w[fp-kept fp-kept]])
    end

    it "leaves a badge that names another event by the time it is written" do
      notices.upsert("fp-gone", title: "Swim Meet", status: "skipped")
      notices.upsert("fp-other", title: "Swimming Carnival", possible_duplicate_of: "fp-gone",
                                 possible_duplicate_title: "Swim Meet")
      allow(notices).to receive(:list).and_wrap_original do |list|
        list.call.tap { notices.upsert("fp-other", possible_duplicate_of: "fp-new", possible_duplicate_title: "Gala") }
      end
      notices.delete("fp-gone")

      expect(notices.get("fp-other")).to include(possible_duplicate_of: "fp-new", possible_duplicate_title: "Gala")
    end

    it "reports a delete as done when only the badges that name the event can't be updated" do
      notices.upsert("fp-one", title: "Book Fair", status: "skipped")
      allow(notices).to receive(:list).and_raise(StandardError, "unavailable")

      expect(notices.delete("fp-one")).to be(true)
      expect(notices.get("fp-one")).to be_nil
    end

    it "deletes skipped notices in chunked transactions rather than one transaction per document" do
      5.times { |i| notices.upsert("fp-bulk-#{i}", title: "Skip #{i}", status: "skipped") }
      expect(fake_client).to receive(:transaction).once.and_call_original

      expect(notices.delete_skipped).to eq(5)
      5.times { |i| expect(notices.get("fp-bulk-#{i}")).to be_nil }
    end

    it "deletes more than 500 events in transactions of at most 500" do
      ids = (0..500).map { |i| "fp-many-#{i}" }
      store["custom_notices"] = ids.to_h { |id| [id, { title: id, status: "skipped" }] }
      expect(fake_client).to receive(:transaction).twice.and_call_original

      expect(notices.delete_skipped(fingerprints: ids)).to eq(501)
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
end
