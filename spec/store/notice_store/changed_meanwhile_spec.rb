# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_store_context"

# A scan, a calendar save or a clean-up reads an event, takes a while, then
# writes. The event can change, be merged or be deleted in between.
RSpec.describe SchoolBell::Store::NoticeStore, "when an event changes during something slow" do
  include_context "with a notice store"

  let!(:read_earlier) { notices.upsert("fp-gala", title: "Swimming Gala", start_date: "2026-11-10") }

  def merge_gala_into_carnival
    notices.upsert("fp-carnival", title: "Swimming Carnival", start_date: "2026-11-10")
    notices.merge_into("fp-gala", "fp-carnival")
  end

  describe "#update_sync after a calendar save" do
    def link(**updates)
      notices.update_sync("fp-gala", status: "approved", cal_event_id: "gcal-1", sync_status: "synced",
                                     sent: read_earlier, **updates)
    end

    it "marks the event as updated when Google was sent older details" do
      expect(link[:details_updated]).to be(false)
      notices.update_fields("fp-gala", start_time: "13:15")
      expect(link[:details_updated]).to be(true)
    end

    it "links the event that was kept when this one was merged" do
      merge_gala_into_carnival
      expect(link)
        .to include(fingerprint: "fp-carnival", status: "approved", cal_event_id: "gcal-1", details_updated: true)
      expect(notices.get("fp-gala")).to include(status: "merged", cal_event_id: nil)
    end

    it "keeps the merge when both parents had pressed Add, which gives one calendar entry" do
      merge_gala_into_carnival
      2.times { expect(link).to include(fingerprint: "fp-carnival", cal_event_id: "gcal-1") }
      expect(notices.get("fp-gala")[:status]).to eq("merged")
    end

    it "brings the event back when the kept one is already in the calendar, so neither entry is forgotten" do
      merge_gala_into_carnival
      approve_notice("fp-carnival", cal_event_id: "gcal-2")
      expect(link).to include(fingerprint: "fp-gala", status: "approved", cal_event_id: "gcal-1")
      expect(notices.get("fp-carnival")[:cal_event_id]).to eq("gcal-2")
    end
  end

  it "refuses other changes to an event that was merged" do
    merge_gala_into_carnival
    expect { notices.update_sync("fp-gala", status: "skipped") }.to raise_error(SchoolBell::Store::NotFoundError)
    expect { notices.update_fields("fp-gala", title: "Gala") }.to raise_error(SchoolBell::Store::NotFoundError)
    expect(notices.get("fp-gala")[:status]).to eq("merged")
  end

  it "saves a newsletter's details to the event that was kept" do
    merge_gala_into_carnival
    saved = notices.upsert("fp-gala", title: "Swimming Gala", start_date: "2026-11-10", start_time: "13:15",
                                      location: "Aquatic Centre", newsletter_sha256: "sha-b")

    expect(saved).to include(fingerprint: "fp-carnival", title: "Swimming Carnival", start_time: "13:15",
                             location: "Aquatic Centre", newsletter_sha256s: ["sha-b"])
    expect(notices.get("fp-gala")).to include(status: "merged", start_time: nil)
  end

  it "still saves to a merged event whose kept one is gone" do
    merge_gala_into_carnival
    store["custom_notices"].delete("fp-carnival")
    expect(notices.upsert("fp-gala", title: "Swimming Gala", start_date: "2026-11-10")[:fingerprint]).to eq("fp-gala")
  end

  it "doesn't merge events that no longer match the details that were compared" do
    kept = notices.upsert("fp-carnival", title: "Swimming Carnival", start_date: "2026-11-10")
    compared = [read_earlier, kept].map { |notice| notice.slice(:fingerprint, :title, :start_date) }
    notices.update_fields("fp-gala", start_date: "2027-05-20")

    expect { notices.merge_into("fp-gala", "fp-carnival", compared: compared) }
      .to raise_error(ArgumentError, /changed/)
    expect(notices.get("fp-gala")).to include(status: "pending", start_date: "2027-05-20")
    notices.update_fields("fp-gala", start_date: "2026-11-10")
    expect(notices.merge_into("fp-gala", "fp-carnival", compared: compared)[:fingerprint]).to eq("fp-carnival")
  end

  it "doesn't merge into an event that the compared one has since been merged into" do
    copy = notices.upsert("fp-copy", title: "Swim Gala", start_date: "2026-11-10")
    compared = [copy, read_earlier].map { |notice| notice.slice(:fingerprint, :title) }
    merge_gala_into_carnival

    expect { notices.merge_into("fp-copy", "fp-gala", compared: compared) }.to raise_error(ArgumentError, /changed/)
    expect(notices.get("fp-copy")[:status]).to eq("pending")
  end
end
