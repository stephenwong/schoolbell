# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/fake_firestore_context"
require_relative "../../../lib/store/firestore_repo"

RSpec.describe SchoolBell::Store::NoticeStore do
  include_context "fake firestore"
  let(:notices) { described_class.new(client: fake_client, prefix: "custom_") }

  def seed_notice(fingerprint, **overrides)
    notices.upsert(fingerprint, overrides)
  end

  def seed_linked_notice(fingerprint, **overrides)
    defaults = { status: "approved", cal_event_id: "gcal-1", sync_status: "synced" }
    seed_notice(fingerprint, **defaults, **overrides)
  end

  describe "merge edge cases" do
    it "rejects self-merges and cycle/namespace batch preflights" do
      notices.upsert("fp-self", title: "Self")
      notices.upsert("fp-cycle-a", title: "A")
      notices.upsert("fp-cycle-b", title: "B", status: "merged", merged_into: "fp-cycle-a")
      expect { notices.merge_into("fp-self", "fp-self") }
        .to raise_error(ArgumentError, /itself/)
      expect { notices.merge_batch(["fp-cycle-a"], "fp-cycle-b") }
        .to raise_error(ArgumentError, /already merged into another one/)
    end

    it "adopts a non-blank quote over a blank target quote" do
      notices.upsert("fp-quote-target", title: "Target", source_quote: "")
      notices.upsert("fp-quote-source", title: "Source", source_quote: "Source quote")
      merged = notices.merge_into("fp-quote-source", "fp-quote-target")
      expect(merged[:source_quote]).to eq("Source quote")
    end
  end

  it "keeps an undated event for long enough once a merge gives it a date" do
    far_date = (Date.today + 400).iso8601
    seed_notice("fp-undated", title: "Photo day", start_date: nil)
    seed_notice("fp-dated", title: "Whole-school photo day", start_date: far_date)

    merged = notices.merge_batch(["fp-dated"], "fp-undated")

    expect(merged[:start_date]).to eq(far_date)
    expect(merged[:expires_at].to_date).to be > Date.parse(far_date)
  end

  it "brings back a skipped event when one that was not skipped is merged into it" do
    seed_notice("fp-skipped", title: "Carnival", status: "skipped")
    seed_linked_notice("fp-linked", title: "Fair", status: "skipped")
    %w[1 2].each { |n| seed_notice("fp-new-#{n}", title: "Carnival #{n}") }
    seed_notice("fp-also-skipped", title: "Carnival again", status: "skipped")
    seed_notice("fp-still-skipped", title: "Old carnival", status: "skipped")

    expect(notices.merge_into("fp-new-1", "fp-skipped")[:status]).to eq("pending")
    expect(notices.merge_batch(["fp-new-2"], "fp-linked", field_overrides: { location: "Oval" }))
      .to include(status: "approved", details_updated: true)
    expect(notices.merge_into("fp-also-skipped", "fp-still-skipped")[:status]).to eq("skipped")
  end

  describe "#merge_into" do
    it "enriches target with blank enrichable fields, unions year_groups, and skips source in a transaction" do
      seed_linked_notice("fp-target",
                         title: "Book Fair",
                         start_date: "2026-08-20",
                         location: "Library",
                         start_time: "",
                         year_groups: ["Kindy", "Year 1"],
                         cal_event_id: "gcal-target")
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
      expect(merged[:year_groups]).to eq(["K-6"])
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
      seed_linked_notice("fp-target", title: "Excursion", start_date: "2026-08-20", cal_event_id: "gcal-t")
      notices.upsert("fp-source", {
                       title: "Excursion", start_date: "2026-08-20", action_required: "Return permission slip"
                     })

      merged = notices.merge_into("fp-source", "fp-target")
      expect(merged[:action_required]).to eq("Return permission slip")
      expect(merged[:details_updated]).to be(true)
    end

    it "refuses to merge an approved or calendar-linked source so its calendar event is not orphaned" do
      notices.upsert("fp-target", { title: "Pending Target", status: "pending" })
      seed_linked_notice("fp-approved-src", title: "Approved Source")
      seed_linked_notice("fp-pending-linked", title: "Linked Pending", status: "pending", cal_event_id: "gcal-2")

      expect { notices.merge_into("fp-approved-src", "fp-target") }
        .to raise_error(ArgumentError, /Google Calendar/)
      expect { notices.merge_into("fp-pending-linked", "fp-target") }
        .to raise_error(ArgumentError, /Google Calendar/)
      expect(notices.get("fp-approved-src")[:status]).to eq("approved")
      expect(notices.get("fp-pending-linked")[:status]).to eq("pending")
    end

    it "allows merging pending sources into an approved target" do
      seed_linked_notice("fp-approved-target", title: "Approved Target")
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
                       start_time: "09:00",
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

    it "clears all_day, enriches section_name, keeps longer quote, and merges mentions in #merge_into" do
      seed_linked_notice("fp-t",
                         title: "Assembly",
                         start_date: "2026-10-12",
                         all_day: true,
                         source_quote: "Assembly Monday",
                         section_name: "",
                         newsletter_sha256: "sha-1",
                         cal_event_id: "gcal-t")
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

    it "allows pending detached sources with stale cal ids, blocks approved-detached (#88)" do
      notices.upsert("fp-target", title: "Target")
      notices.upsert("fp-detached", title: "Detached", status: "pending", cal_event_id: "gcal-old",
                                    sync_status: "detached")
      merged = notices.merge_into("fp-detached", "fp-target")
      expect(merged[:fingerprint]).to eq("fp-target")
      expect(notices.get("fp-detached")[:status]).to eq("merged")

      notices.upsert("fp-approved-detached", title: "Approved Detached", status: "approved",
                                             cal_event_id: "gcal-old", sync_status: "detached")
      expect { notices.merge_into("fp-approved-detached", "fp-target") }
        .to raise_error(ArgumentError, /Google Calendar/)
    end

    it "flags details_updated when a merge only unions year groups into a fully populated approved target (#128)" do
      seed_linked_notice("fp-target",
                         title: "Assembly", start_date: "2026-08-20", start_time: "09:00", end_time: "10:00",
                         location: "Hall", action_required: true, deadline: "2026-08-18",
                         section_name: "Dates", source_quote: "Assembly in the hall.", all_day: false,
                         year_groups: ["Year 3"])
      notices.upsert("fp-source", { title: "Assembly (again)", year_groups: ["Year 4"] })

      merged = notices.merge_into("fp-source", "fp-target")

      expect(merged[:year_groups]).to eq(["Year 3", "Year 4"])
      expect(merged[:details_updated]).to be(true)
    end
  end

  describe "a \"Possible duplicate\" badge on the kept event" do
    before do
      seed_notice("fp-kept", title: "Swimming Carnival", possible_duplicate_of: "fp-copy",
                             possible_duplicate_title: "Swim Meet")
      seed_notice("fp-copy", title: "Swim Meet")
      seed_notice("fp-other", title: "Swim Meet for Primary")
    end

    it "goes when the event it names reaches the kept one through another copy" do
      notices.merge_into("fp-copy", "fp-other")
      merged = notices.merge_into("fp-other", "fp-kept")

      expect(merged).to include(possible_duplicate_of: nil, possible_duplicate_title: nil)
    end

    it "stays while the event it names is still on its own" do
      expect(notices.merge_into("fp-other", "fp-kept")[:possible_duplicate_of]).to eq("fp-copy")
    end

    it "never names the kept event itself, when a repeat of a merged event was flagged" do
      notices.merge_into("fp-other", "fp-kept")
      saved = notices.upsert("fp-other", title: "Swim Meet for Primary", possible_duplicate_of: "fp-kept",
                                         possible_duplicate_title: "Swimming Carnival")

      expect(saved).to include(fingerprint: "fp-kept", possible_duplicate_of: "fp-copy",
                               possible_duplicate_title: "Swim Meet")
    end
  end

  describe "already-merged sources (#16)" do
    it "re-merging into a different target raises and leaves both targets and the source chain untouched" do
      notices.upsert("fp-a", title: "A", location: "Hall")
      notices.upsert("fp-b", title: "B")
      notices.upsert("fp-c", title: "C")
      notices.merge_into("fp-a", "fp-b")
      before_b = notices.get("fp-b")
      before_c = notices.get("fp-c")

      expect { notices.merge_into("fp-a", "fp-c") }
        .to raise_error(ArgumentError, /already merged/)

      expect(notices.get("fp-a")[:merged_into]).to eq("fp-b")
      expect(notices.get("fp-b")).to eq(before_b)
      expect(notices.get("fp-c")).to eq(before_c)
    end

    it "same-target retry is a no-op success with no writes" do
      notices.upsert("fp-a", title: "A", location: "Hall")
      notices.upsert("fp-b", title: "B")
      notices.merge_into("fp-a", "fp-b")
      before_b = notices.get("fp-b")
      before_a = notices.get("fp-a")

      result = notices.merge_into("fp-a", "fp-b")

      expect(result[:fingerprint]).to eq("fp-b")
      expect(notices.get("fp-b")).to eq(before_b)
      expect(notices.get("fp-a")).to eq(before_a)
    end

    it "rejects re-merge of a merged source whose merged_into is blank" do
      store["custom_notices"] = {
        "fp-a" => { title: "A", status: "merged", merged_into: nil },
        "fp-b" => { title: "B", status: "pending" }
      }

      expect { notices.merge_into("fp-a", "fp-b") }
        .to raise_error(ArgumentError, /already merged/)
    end

    it "re-merging through a two-step merged chain into its root is a no-op" do
      notices.upsert("fp-c", title: "C", location: "Hall")
      notices.upsert("fp-b", title: "B", status: "merged", merged_into: "fp-c")
      notices.upsert("fp-a", title: "A", status: "merged", merged_into: "fp-b")
      before_c = notices.get("fp-c")

      result = notices.merge_into("fp-a", "fp-c")

      expect(result[:fingerprint]).to eq("fp-c")
      expect(notices.get("fp-a")[:merged_into]).to eq("fp-b")
      expect(notices.get("fp-c")).to eq(before_c)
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
      expect(merged[:year_groups]).to eq(["K-6"])
      expect(notices.get("fp-src-1")[:status]).to eq("merged")
      expect(notices.get("fp-src-2")[:status]).to eq("merged")
    end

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

    it "rejects more than 10 sources at store level and merges nothing" do
      notices.upsert("fp-target", title: "Target")
      ids = (1..11).map do |i|
        notices.upsert("fp-many-#{i}", title: "S#{i}")
        "fp-many-#{i}"
      end

      expect { notices.merge_batch(ids, "fp-target") }
        .to raise_error(ArgumentError, /max 10/)
      expect(notices.get("fp-many-1")[:status]).to eq("pending")
    end

    it "runs the whole batch in a single transaction including overrides (#72)" do
      notices.upsert("fp-target", title: "Target")
      notices.upsert("fp-a", title: "A")
      notices.upsert("fp-b", title: "B")

      expect(fake_client).to receive(:transaction).once.and_call_original
      merged = notices.merge_batch(%w[fp-a fp-b], "fp-target", field_overrides: { title: "Overridden" })

      expect(merged[:title]).to eq("Overridden")
      expect(notices.get("fp-a")[:status]).to eq("merged")
      expect(notices.get("fp-b")[:status]).to eq("merged")
    end

    it "is all-or-nothing when a later source changes under it, losing no overrides silently (#72)" do
      notices.upsert("fp-target", title: "Target")
      notices.upsert("fp-a", title: "A")
      notices.upsert("fp-b", title: "B")
      allow(fake_client).to receive(:transaction).and_wrap_original do |original, &block|
        current = store.dig("custom_notices", "fp-b")
        current&.merge!(status: "approved", cal_event_id: "gcal-b", sync_status: "synced")
        original.call(&block)
      end

      expect { notices.merge_batch(%w[fp-a fp-b], "fp-target", field_overrides: { title: "Overridden" }) }
        .to raise_error(ArgumentError, /Google Calendar/)
      expect(notices.get("fp-a")[:status]).to eq("pending")
      expect(notices.get("fp-target")[:title]).to eq("Target")
    end

    it "clamps an inverted date range produced by field overrides (#20)" do
      notices.upsert("fp-target", title: "Fair", start_date: "2026-06-01", end_date: "2026-06-03")
      notices.upsert("fp-a", title: "A")

      merged = notices.merge_batch(["fp-a"], "fp-target", field_overrides: { start_date: "2026-06-10" })

      expect(merged[:start_date]).to eq("2026-06-10")
      expect(merged[:end_date]).to be_nil
    end

    it "refuses a batch containing an approved or calendar-linked source before merging earlier sources" do
      notices.upsert("fp-target", title: "Target")
      notices.upsert("fp-a", title: "Source A")
      seed_linked_notice("fp-approved", title: "Approved")

      expect { notices.merge_batch(%w[fp-a fp-approved], "fp-target") }
        .to raise_error(ArgumentError, /Google Calendar/)
      expect(notices.get("fp-a")[:status]).to eq("pending")
    end
  end

  describe "#merge_batch already-merged sources (#16)" do
    it "treats an already-merged source pointing at the batch target as a no-op without rewriting the target" do
      notices.upsert("fp-b", title: "B", location: "Hall")
      notices.upsert("fp-a", title: "A", status: "merged", merged_into: "fp-b")
      before_b = notices.get("fp-b")

      merged = notices.merge_batch(["fp-a"], "fp-b")

      expect(merged[:fingerprint]).to eq("fp-b")
      expect(notices.get("fp-b")).to eq(before_b)
      expect(notices.get("fp-a")[:merged_into]).to eq("fp-b")
    end

    it "aborts the whole batch when an already-merged source points at a different root" do
      notices.upsert("fp-b", title: "B")
      notices.upsert("fp-c", title: "C")
      notices.upsert("fp-a", title: "A", status: "merged", merged_into: "fp-b")

      expect { notices.merge_batch(["fp-a"], "fp-c") }
        .to raise_error(ArgumentError, "One of these events was already merged into another one. " \
                                       "Refresh the page and try again.")
      expect(notices.get("fp-a")[:merged_into]).to eq("fp-b")
      expect(notices.get("fp-c")[:title]).to eq("C")
    end

    it "aborts the batch when an already-merged source chain cycles" do
      notices.upsert("fp-c", title: "C")
      notices.upsert("fp-a", title: "A", status: "merged", merged_into: "fp-b")
      notices.upsert("fp-b", title: "B", status: "merged", merged_into: "fp-a")

      expect { notices.merge_batch(["fp-a"], "fp-c") }
        .to raise_error(ArgumentError, /already merged into another one/)
      expect(notices.get("fp-c")[:title]).to eq("C")
    end

    it "aborts the batch when an already-merged source points at a missing notice" do
      notices.upsert("fp-c", title: "C")
      notices.upsert("fp-a", title: "A", status: "merged", merged_into: "fp-gone")

      expect { notices.merge_batch(["fp-a"], "fp-c") }
        .to raise_error(ArgumentError, /already merged into another one/)
      expect(notices.get("fp-c")[:title]).to eq("C")
    end

    it "clears the target reciprocal possible-duplicate flag when that source folds into the batch" do
      notices.upsert("fp-target", title: "Target", possible_duplicate_of: "fp-src",
                                  possible_duplicate_title: "Source")
      notices.upsert("fp-src", title: "Source", location: "Hall")

      merged = notices.merge_batch(["fp-src"], "fp-target")

      expect(merged[:location]).to eq("Hall")
      expect(merged[:possible_duplicate_of]).to be_nil
      expect(merged[:possible_duplicate_title]).to be_nil
      expect(notices.get("fp-target")[:possible_duplicate_of]).to be_nil
    end
  end
end
