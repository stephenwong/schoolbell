# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/firestore_repo"
require_relative "../../lib/store/routine_store"

RSpec.describe SchoolBell::Store::RoutineStore do
  include_context "fake firestore"
  let(:routines) { described_class.new(client: fake_client, prefix: "test_") }
  let(:now) { Time.utc(2026, 5, 1, 10, 0, 0) }
  let(:ttl_seconds) { described_class::DATE_ANCHORED_TTL_DAYS * described_class::SECONDS_PER_DAY }
  let(:min_ttl_seconds) { described_class::MIN_TTL_DAYS * described_class::SECONDS_PER_DAY }

  def seed_routine(fingerprint, attrs:, cal_event_id:, status:, sync_status:)
    routines.upsert(fingerprint, attrs, now: now)
    routines.update_sync(fingerprint, status: status, cal_event_id: cal_event_id, sync_status: sync_status, now: now)
  end

  describe "#upsert and #get" do
    it "inserts a new routine with defaults and 180-day expires_at TTL" do
      saved = routines.upsert("fp-1", {
                                title: "Sport Uniform",
                                year_groups: ["Year 3"],
                                days_of_week: %w[TU FR],
                                effective_label: "Term 2",
                                newsletter_sha256: "sha-abc",
                                source_quote: "Year 3 sport days are Tuesday and Friday."
                              }, now: now)

      expect(saved[:fingerprint]).to eq("fp-1")
      expect(saved[:title]).to eq("Sport Uniform")
      expect(saved[:year_groups]).to eq(["Year 3"])
      expect(saved[:days_of_week]).to eq(%w[TU FR])
      expect(saved[:status]).to eq("pending")
      expect(saved[:reminder_time]).to eq("07:00")
      expect(saved[:source]).to eq("extracted")
      expect(saved[:sync_status]).to eq("unsynced")
      expect(saved[:expires_at]).to eq(now + ttl_seconds)

      fetched = routines.get("fp-1")
      expect(fetched[:title]).to eq("Sport Uniform")
      expect(store.keys).to eq(["test_routines"])
    end

    it "preserves existing status, cal_event_id, and sync_status on re-ingest" do
      routines.upsert("fp-1", { title: "Library Day", days_of_week: ["WE"] }, now: now)
      routines.update_sync("fp-1", status: "added", cal_event_id: "gcal-1", sync_status: "synced", now: now)

      reingested = routines.upsert("fp-1", {
                                     title: "Library Day Updated",
                                     days_of_week: ["WE"],
                                     status: "pending",
                                     cal_event_id: nil,
                                     sync_status: "unsynced"
                                   }, now: now + 60)

      expect(reingested[:title]).to eq("Library Day")
      expect(reingested[:status]).to eq("added")
      expect(reingested[:cal_event_id]).to eq("gcal-1")
      expect(reingested[:sync_status]).to eq("synced")
    end

    it "preserves existing enrichable fields when incoming values are nil or blank" do
      routines.upsert("fp-1", {
                        title: "Library Day",
                        days_of_week: ["WE"],
                        effective_label: "Term 2",
                        start_date: "2026-04-28",
                        end_date: "2026-07-03"
                      }, now: now)

      reingested = routines.upsert("fp-1", {
                                     title: "Library Day",
                                     days_of_week: ["WE"],
                                     effective_label: "   ",
                                     start_date: nil,
                                     end_date: ""
                                   }, now: now + 60)

      expect(reingested[:effective_label]).to eq("Term 2")
      expect(reingested[:start_date]).to eq("2026-04-28")
      expect(reingested[:end_date]).to eq("2026-07-03")
    end

    it "returns nil when missing" do
      expect(routines.get("missing")).to be_nil
    end

    it "preserves explicit status/sync/source for a brand-new upsert" do
      created = routines.upsert("fp-explicit", {
                                  title: "Band", days_of_week: ["MO"], status: "approved",
                                  sync_status: "synced", source: "manual"
                                }, now: now)

      expect(created[:status]).to eq("approved")
      expect(created[:sync_status]).to eq("synced")
      expect(created[:source]).to eq("manual")
    end
  end

  describe "#create" do
    let(:hostile_attrs) do
      { title: "Band", days_of_week: ["MO"], status: "approved", sync_status: "synced",
        source: "extracted", cal_event_id: "evt-1", reminder_time: "06:45" }
    end

    def expect_forced_manual_defaults(record)
      expect(record[:source]).to eq("manual")
      expect(record[:status]).to eq("pending")
      expect(record[:sync_status]).to eq("unsynced")
    end

    it "generates a 64-hex fingerprint and sets manual defaults" do
      created = routines.create({
                                  title: "Swim Bag",
                                  year_groups: ["Year 1"],
                                  days_of_week: ["TH"],
                                  reminder_time: "06:45"
                                }, now: now)

      expect(created[:fingerprint]).to match(/\A[0-9a-f]{64}\z/)
      expect(created[:source]).to eq("manual")
      expect(created[:status]).to eq("pending")
      expect(created[:reminder_time]).to eq("06:45")
    end

    it "defaults reminder_time to 07:00" do
      created = routines.create({ title: "Library Book", days_of_week: ["MO"] }, now: now)
      expect(created[:reminder_time]).to eq("07:00")
    end

    it "clears a caller-supplied cal_event_id on create (#80)" do
      created = routines.create(hostile_attrs, now: now)

      expect_forced_manual_defaults(created)
      expect(created[:cal_event_id]).to be_nil
    end

    it "forces manual/pending/unsynced state even when attrs supply other values" do
      created = routines.create(hostile_attrs, now: now)

      expect_forced_manual_defaults(created)
      expect(created[:reminder_time]).to eq("06:45")
    end
  end

  describe "expires_at TTL calculation" do
    it "pins the shared retention TTL to 180 days with a 30-day minimum floor" do
      expect(described_class::DATE_ANCHORED_TTL_DAYS).to eq(180)
      expect(described_class::MIN_TTL_DAYS).to eq(30)
    end

    it "anchors expires_at to a future end_date UTC midnight + 180 days" do
      saved = routines.upsert("fp-end", {
                                title: "Band", days_of_week: ["MO"], start_date: "2026-05-04", end_date: "2026-12-20"
                              }, now: now)
      expect(saved[:expires_at]).to eq(Time.utc(2026, 12, 20) + ttl_seconds)
    end

    it "recalculates expires_at on update_fields when end_date changes" do
      created = routines.create({ title: "Band", days_of_week: ["MO"], start_date: "2026-05-04",
                                  end_date: "2026-12-20" }, now: now)
      expect(created[:expires_at]).to eq(Time.utc(2026, 12, 20) + ttl_seconds)

      updated = routines.update_fields(created[:fingerprint], { end_date: "2027-12-20" }, now: now)
      expect(updated[:expires_at]).to eq(Time.utc(2027, 12, 20) + ttl_seconds)
    end

    it "disables TTL for a calendar-linked routine with no end_date" do
      synced = seed_routine("fp-synced", attrs: { title: "Assembly", days_of_week: ["FR"] },
                                         cal_event_id: "cal-1", status: "synced", sync_status: "synced")
      expect(synced[:expires_at]).to be_nil
      expect(store["test_routines"]["fp-synced"].key?(:expires_at)).to be(true)

      reingested = routines.upsert("fp-synced", { title: "Assembly", days_of_week: ["FR"] }, now: now + 60)
      expect(reingested[:expires_at]).to be_nil
    end

    it "keeps a finite TTL for a detached routine with no end_date" do
      detached = seed_routine("fp-detached", attrs: { title: "Assembly", days_of_week: ["FR"] },
                                             cal_event_id: "cal-1", status: "synced", sync_status: "detached")
      expect(detached[:expires_at]).to eq(now + ttl_seconds)
    end

    it "anchors linked routines with end_date and falls back for unlinked invalid dates" do
      synced = seed_routine("fp-linked-end", attrs: { title: "Band", days_of_week: ["MO"], end_date: "2027-12-20" },
                                             cal_event_id: "cal-1", status: "synced", sync_status: "synced")
      expect(synced[:expires_at]).to eq(Time.utc(2027, 12, 20) + ttl_seconds)

      unlinked = routines.upsert("fp-bad-unlinked", { title: "Band", days_of_week: ["MO"], end_date: "not-a-date" },
                                 now: now)
      expect(unlinked[:expires_at]).to eq(now + ttl_seconds)
    end

    it "disables TTL for a calendar-linked routine with an unparseable end_date" do
      synced = seed_routine("fp-bad-date", attrs: { title: "Band", days_of_week: ["MO"], end_date: "not-a-date" },
                                           cal_event_id: "cal-bad", status: "synced", sync_status: "synced")
      expect(synced[:expires_at]).to be_nil
    end

    it "floors a past end_date at now + 30 days" do
      saved = routines.upsert("fp-past", { title: "Past", days_of_week: ["MO"], end_date: "2020-01-01" }, now: now)
      expect(saved[:expires_at]).to eq(now + min_ttl_seconds)
    end

    it "preserves existing non-blank newsletter_sha256 on re-upsert and adopts incoming when blank" do
      routines.upsert("fp-sha", { title: "Library", days_of_week: ["TU"], newsletter_sha256: "sha-1" }, now: now)
      updated = routines.upsert("fp-sha", { title: "Library", days_of_week: ["TU"], newsletter_sha256: "sha-2" },
                                now: now + 60)
      expect(updated[:newsletter_sha256]).to eq("sha-1")

      routines.upsert("fp-nil-sha", { title: "Sport", days_of_week: ["FR"], newsletter_sha256: nil }, now: now)
      adopted = routines.upsert("fp-nil-sha", { title: "Sport", days_of_week: ["FR"], newsletter_sha256: "sha-3" },
                                now: now + 60)
      expect(adopted[:newsletter_sha256]).to eq("sha-3")
    end
  end

  describe "newsletter_sha256s multi-newsletter tracking (BL-027)" do
    it "derives newsletter_sha256s from a legacy primary-only routine and [] for manual routines" do
      store["test_routines"] = {
        "fp-legacy" => { "title" => "Legacy", "newsletter_sha256" => "sha-a" },
        "fp-manual" => { "title" => "Manual", "source" => "manual" }
      }

      expect(routines.get("fp-legacy")[:newsletter_sha256s]).to eq(["sha-a"])
      expect(routines.get("fp-manual")[:newsletter_sha256s]).to eq([])
    end

    it "records a second newsletter on re-upsert while preserving the primary SHA" do
      routines.upsert("fp-1", { title: "Library", days_of_week: ["WE"], newsletter_sha256: "sha-a" }, now: now)
      updated = routines.upsert("fp-1", { title: "Library", days_of_week: ["WE"],
                                          newsletter_sha256: "sha-b" }, now: now + 60)

      expect(updated[:newsletter_sha256]).to eq("sha-a")
      expect(updated[:newsletter_sha256s]).to eq(%w[sha-a sha-b])
    end

    it "keeps the main newsletter and the latest 19" do
      many = (1..21).map { |i| "sha-#{i}" }
      record = routines.normalize("fp-cap", { newsletter_sha256: "sha-0", newsletter_sha256s: many })

      expect(record[:newsletter_sha256s].size).to eq(20)
      expect(record[:newsletter_sha256s].first).to eq("sha-0")
      expect(record[:newsletter_sha256s][1]).to eq("sha-3")
      expect(record[:newsletter_sha256s].last).to eq("sha-21")
    end

    it "rewrites newsletter_sha256s on reassign, including secondary-only matches, deduplicating" do
      routines.upsert("fp-secondary", { title: "Library", days_of_week: ["WE"],
                                        newsletter_sha256: "sha-other",
                                        newsletter_sha256s: %w[sha-other sha-new sha-old] }, now: now)

      moved = routines.reassign_newsletter_sha256(from_sha256: "sha-old", to_sha256: "sha-new")

      expect(moved).to eq(1)
      record = routines.get("fp-secondary")
      expect(record[:newsletter_sha256]).to eq("sha-other")
      expect(record[:newsletter_sha256s]).to eq(%w[sha-other sha-new])
    end
  end

  describe "#reassign_newsletter_sha256" do
    it "moves matching routines to another newsletter sha, recomputing TTL from the unchanged end_date" do
      routines.upsert("fp-a", { title: "Library", days_of_week: ["TU"], end_date: "2099-01-01",
                                newsletter_sha256: "sha-old" }, now: now)
      routines.upsert("fp-b", { title: "Sport", days_of_week: ["FR"], newsletter_sha256: "sha-other" }, now: now)
      expires_before = routines.get("fp-a")[:expires_at]

      moved = routines.reassign_newsletter_sha256(from_sha256: "sha-old", to_sha256: "sha-new")

      expect(moved).to eq(1)
      moved_routine = routines.get("fp-a")
      expect(moved_routine[:newsletter_sha256]).to eq("sha-new")
      expect(moved_routine[:title]).to eq("Library")
      expect(moved_routine[:expires_at]).to eq(expires_before)
      expect(routines.get("fp-b")[:newsletter_sha256]).to eq("sha-other")
    end

    it "keeps a newsletter link that another scan saves at the same moment" do
      routine = { title: "Library", days_of_week: ["TU"], newsletter_sha256: "sha-old" }
      routines.upsert("fp-a", routine, now: now)
      allow(routines).to receive(:list).and_wrap_original do |original|
        original.call.tap { routines.upsert("fp-a", routine.merge(newsletter_sha256: "sha-next"), now: now) }
      end

      expect(routines.reassign_newsletter_sha256(from_sha256: "sha-old", to_sha256: "sha-new")).to eq(1)
      expect(routines.get("fp-a")[:newsletter_sha256s]).to eq(%w[sha-new sha-next])
    end

    it "returns 0 and changes nothing for a blank or identical sha pair" do
      routines.upsert("fp-a", { title: "Library", days_of_week: ["TU"], newsletter_sha256: "sha-old" }, now: now)

      expect(routines.reassign_newsletter_sha256(from_sha256: "", to_sha256: "sha-new")).to eq(0)
      expect(routines.reassign_newsletter_sha256(from_sha256: "sha-old", to_sha256: "sha-old")).to eq(0)
      expect(routines.get("fp-a")[:newsletter_sha256]).to eq("sha-old")
    end
  end

  describe "#list" do
    it "lists all routines or filters by newsletter_sha256" do
      routines.upsert("fp-a", { title: "A", days_of_week: ["MO"], newsletter_sha256: "sha-1" }, now: now)
      routines.upsert("fp-b", { title: "B", days_of_week: ["TU"], newsletter_sha256: "sha-2" }, now: now)

      expect(routines.list.map { |r| r[:fingerprint] }).to contain_exactly("fp-a", "fp-b")
      expect(routines.list(newsletter_sha256: "sha-1").map { |r| r[:fingerprint] }).to eq(["fp-a"])
    end

    it "returns every routine past the 500 cap via internal cursor paging (#94)" do
      docs = {}
      (0...520).each do |i|
        docs[format("fp-%04d", i)] = { title: "R#{i}", days_of_week: ["MO"],
                                       newsletter_sha256: i.even? ? "sha-even" : "sha-odd" }
      end
      store["test_routines"] = docs

      expect(routines.list.size).to eq(520)
      expect(routines.list(newsletter_sha256: "sha-even").size).to eq(260)
    end
  end

  describe "#update_fields" do
    it "updates allowed mutable fields only" do
      routines.upsert("fp-1", { title: "Old", days_of_week: ["MO"], source: "extracted" }, now: now)
      updated = routines.update_fields("fp-1", {
                                         title: "New",
                                         year_groups: ["Year 4"],
                                         days_of_week: %w[MO WE],
                                         effective_label: "Term 3",
                                         start_date: "2026-07-20",
                                         end_date: "2026-09-25",
                                         reminder_time: "07:15",
                                         source: "hacked"
                                       }, now: now + 30)

      expect(updated[:title]).to eq("New")
      expect(updated[:year_groups]).to eq(["Year 4"])
      expect(updated[:days_of_week]).to eq(%w[MO WE])
      expect(updated[:effective_label]).to eq("Term 3")
      expect(updated[:start_date]).to eq("2026-07-20")
      expect(updated[:end_date]).to eq("2026-09-25")
      expect(updated[:reminder_time]).to eq("07:15")
      expect(updated[:source]).to eq("extracted")
    end

    it "raises NotFoundError when missing" do
      expect { routines.update_fields("missing", { title: "X" }) }
        .to raise_error(SchoolBell::Store::NotFoundError)
    end
  end

  describe "#update_sync" do
    it "updates sync metadata and raises NotFoundError when missing" do
      routines.upsert("fp-1", { title: "Sport", days_of_week: ["FR"] }, now: now)
      updated = routines.update_sync("fp-1", status: "added", cal_event_id: "evt-9", sync_status: "synced", now: now)
      expect(updated[:status]).to eq("added")
      expect(updated[:cal_event_id]).to eq("evt-9")
      expect(updated[:sync_status]).to eq("synced")

      expect { routines.update_sync("missing", status: "added") }
        .to raise_error(SchoolBell::Store::NotFoundError)
    end
  end

  describe "#delete" do
    it "deletes the document" do
      routines.upsert("fp-1", { title: "Sport", days_of_week: ["FR"] }, now: now)
      routines.delete("fp-1")
      expect(routines.get("fp-1")).to be_nil
    end

    it "raises NotFoundError when deleting a missing routine" do
      expect { routines.delete("missing") }
        .to raise_error(SchoolBell::Store::NotFoundError, "Routine missing not found")
    end

    it "refuses to delete a routine still linked to Google Calendar" do
      seed_routine("fp-1", attrs: { title: "Sport", days_of_week: ["FR"] },
                           cal_event_id: "cal-r-1", status: "synced", sync_status: "created")
      expect { routines.delete("fp-1") }.to raise_error(ArgumentError, /Google Calendar/)
      expect(routines.get("fp-1")).not_to be_nil
    end

    it "allows deleting a detached routine with a stale cal_event_id" do
      seed_routine("fp-1", attrs: { title: "Sport", days_of_week: ["FR"] },
                           cal_event_id: "cal-r-1", status: "synced", sync_status: "detached")
      routines.delete("fp-1")
      expect(routines.get("fp-1")).to be_nil
    end
  end

  it "asks for a routine to be added again when its days changed before Google answered" do
    sent = routines.upsert("fp-1", { title: "Sport", days_of_week: ["FR"] })
    link = { status: "synced", cal_event_id: "cal-1", sync_status: "synced", sent: sent }

    expect(routines.update_sync("fp-1", **link)).to include(status: "synced", sync_status: "synced")
    routines.update_fields("fp-1", { days_of_week: ["TH"] })
    expect(routines.update_sync("fp-1", **link))
      .to include(status: "pending", sync_status: "unsynced", cal_event_id: "cal-1")
  end

  it "keeps asking for a review of days that an unsure mention changed before Google answered" do
    sent = routines.upsert("fp-1", { title: "Sport", days_of_week: ["FR"], needs_review: false })
    routines.upsert("fp-1", { title: "Sport", days_of_week: ["TH"], needs_review: true })

    expect(routines.update_sync("fp-1", status: "synced", cal_event_id: "cal-1", sync_status: "synced", sent: sent))
      .to include(status: "pending", needs_review: true)
  end

  describe "transactional_update without a block" do
    it "applies the updates and returns the merged record" do
      routines.upsert("fp-1", { title: "Old", days_of_week: ["MO"] }, now: now)
      doc_ref = routines.send(:col, "routines").doc("fp-1")

      doc_id, merged = routines.send(
        :transactional_update, doc_ref, { title: "New" }, now: now,
                                                          not_found_message: "Routine fp-1 not found"
      )

      expect(doc_id).to eq("fp-1")
      expect(merged[:title]).to eq("New")
      expect(routines.get("fp-1")[:title]).to eq("New")
    end
  end

  describe "#upsert with minimal existing document" do
    it "does not fail when existing doc lacks status, sync_status, and cal_event_id" do
      fake_client.col("test_routines").doc("fp-min").set({ title: "Old" })
      record = routines.upsert("fp-min", { title: "Updated", days_of_week: ["TU"] }, now: now)
      expect(record).to include(title: "Old", days_of_week: ["TU"])
      expect(record[:status]).to eq("pending")
      expect(record[:sync_status]).to eq("unsynced")
      expect(record[:cal_event_id]).to be_nil
    end
  end
end
