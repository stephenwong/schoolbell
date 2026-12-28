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

  it "clears a calendar link only for the entry that was removed, and not once the event is added back" do
    allow(Time).to receive(:now).and_return(Time.utc(2026, 5, 1))
    { "skipped" => "gone", "pending" => "gone", "approved" => "gone", "other" => "newer" }.each do |id, event_id|
      notices.upsert(id, title: id, cal_event_id: event_id, sync_status: "synced",
                         status: id == "other" ? "skipped" : id)
    end

    results = %w[skipped pending approved other].to_h do |id|
      returned = notices.clear_calendar_link(id, event_id: "gone")
      expect(returned).to eq(notices.get(id))
      [id, returned.values_at(:cal_event_id, :sync_status, :status, :expires_at)]
    end

    expires = Time.utc(2026, 5, 1) + (180 * 86_400)
    expect(results).to eq(
      "skipped" => [nil, "unsynced", "skipped", expires], "pending" => [nil, "unsynced", "pending", expires],
      "approved" => ["gone", "synced", "approved", nil], "other" => ["newer", "synced", "skipped", nil]
    )
    expect { notices.clear_calendar_link("missing", event_id: "gone") }
      .to raise_error(SchoolBell::Store::NotFoundError)
  end

  it "brings a skipped event back to review, and changes nothing if it is no longer skipped" do
    { "linked" => "synced", "detached" => "detached", "added" => "synced" }.each do |id, sync_status|
      notices.upsert(id, title: id, cal_event_id: "gcal-1", sync_status: sync_status,
                         status: id == "added" ? "approved" : "skipped")
    end
    notices.upsert("plain", title: "plain", status: "skipped")
    notices.upsert("merged", title: "merged", status: "merged", merged_into: "plain")

    results = %w[linked detached plain added merged].to_h do |id|
      returned = notices.bring_back(id)
      expect(returned).to eq(notices.get(id))
      [id, returned.values_at(:status, :sync_status, :cal_event_id)]
    end

    expect(results).to eq(
      "linked" => %w[pending unsynced gcal-1], "detached" => %w[pending detached gcal-1],
      "plain" => ["pending", "unsynced", nil], "added" => %w[approved synced gcal-1],
      "merged" => ["merged", "unsynced", nil]
    )
    expect(notices.get("linked")[:expires_at]).to be_nil
    expect { notices.bring_back("missing") }.to raise_error(SchoolBell::Store::NotFoundError)
  end

  describe "conditional deduper-only writes (#15)" do
    def calendar(id, sync_status)
      notices.update_sync(id, cal_event_id: "gcal-1", sync_status: sync_status)
    end

    it "skips only an event that is still pending and not in a calendar" do
      %w[pending detached synced added merged target].each { |id| notices.upsert(id, title: id) }
      calendar("detached", "detached")
      calendar("synced", "synced")
      approve_notice("added", cal_event_id: "gcal-2")
      notices.merge_into("merged", "target")

      results = %w[pending detached synced added merged missing].to_h do |id|
        applied = notices.skip_if_pending_unlinked(id)
        [id, [applied&.fetch(:status), notices.get(id)&.fetch(:status)]]
      end

      expect(results).to eq(
        "pending" => %w[skipped skipped], "detached" => %w[skipped skipped],
        "synced" => [nil, "pending"], "added" => [nil, "approved"],
        "merged" => [nil, "merged"], "missing" => [nil, nil]
      )
    end

    it "flags a possible duplicate under the same rule" do
      %w[detached synced].each { |id| notices.upsert(id, title: id) }
      calendar("detached", "detached")
      calendar("synced", "synced")

      flag = lambda do |id|
        notices.flag_possible_duplicate_if_pending_unlinked(id, target_fingerprint: "fp-t", target_title: "T")
      end

      expect(flag.call("detached")).to include(possible_duplicate_of: "fp-t", possible_duplicate_title: "T")
      expect(flag.call("synced")).to be_nil
      expect(notices.get("synced")[:possible_duplicate_of]).to be_nil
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

      expect(notices.bulk_update_sync([], status: "skipped")).to eq([])
      expect(fake_client).to receive(:transaction).once.and_call_original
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
      notices.upsert("fp-exp-restored", title: "Restored", cal_event_id: "gcal-old", sync_status: "detached")
      notices.merge_into("fp-exp-merged", "fp-exp-target")

      updated = notices.bulk_update_sync(
        %w[fp-exp-pending fp-exp-approved fp-exp-merged fp-exp-restored fp-exp-missing],
        status: "skipped", expected_status: "pending"
      )

      expect(notices.get("fp-exp-pending")[:status]).to eq("skipped")
      expect(notices.get("fp-exp-approved")[:status]).to eq("approved")
      expect(notices.get("fp-exp-merged")[:status]).to eq("merged")
      by_fp = updated.to_h { |n| [n[:fingerprint], n] }
      expect(by_fp.keys).to contain_exactly("fp-exp-pending", "fp-exp-approved", "fp-exp-merged", "fp-exp-restored")
      expect(by_fp["fp-exp-restored"][:status]).to eq("skipped")
      expect(by_fp["fp-exp-approved"][:status]).to eq("approved")
      expect(by_fp["fp-exp-merged"][:status]).to eq("merged")
    end

    it "with may_be_linked, changes an event with an entry or a reminder only if it's listed for that" do
      link = { cal_event_id: "cal-1", sync_status: "synced" }
      events = {
        "plain" => {}, "added" => { status: "approved", **link }, "removed-by-hand" =>
          { status: "approved", **link, sync_status: "detached" }, "back-to-review" => link,
        "reminder" => { reminder_event_id: "r1" }, "both" => { reminder_event_id: "r2", **link },
        "merged" => { status: "merged", merged_into: "plain" },
        "skipped" => { status: "skipped" }
      }
      skip_all = lambda do |**options|
        store["custom_notices"] = events.to_h { |id, event| [id, { title: id, status: "pending", **event }] }
        saved = notices.bulk_update_sync(events.keys, status: "skipped", expected_status: %w[pending approved],
                                                      now: Time.utc(2026, 6, 1), **options)
        expect(saved.map { |event| event[:fingerprint] }).to eq(events.keys)
        saved.select { |event| event[:updated_at] == Time.utc(2026, 6, 1) }.map { |event| event[:fingerprint] }
      end

      listed = %w[added reminder both merged skipped]
      expect(skip_all.call(may_be_linked: { entry: [], reminder: [] })).to eq(%w[plain removed-by-hand])
      expect(skip_all.call(may_be_linked: { entry: listed, reminder: listed }))
        .to eq(%w[plain added removed-by-hand reminder both])
      # Listed only for a reminder, so an entry added since stays.
      expect(skip_all.call(may_be_linked: { entry: [], reminder: listed })).to eq(%w[plain removed-by-hand reminder])
      expect(skip_all.call).to eq(%w[plain added removed-by-hand back-to-review])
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
      notices.upsert("fp-keep", title: "Keep", status: "pending")
      expect(fake_client).to receive(:transaction).once.and_call_original

      expect(notices.delete_skipped).to eq(2)
      expect(notices.get("fp-keep")).not_to be_nil
      expect(notices.get("fp-plain")).to be_nil
      expect(notices.get("fp-detached")).to be_nil
      expect(notices.get("fp-linked")).not_to be_nil
    end
  end

  describe "delete rechecks" do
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
