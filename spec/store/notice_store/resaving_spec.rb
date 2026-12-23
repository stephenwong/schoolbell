# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_store_context"

RSpec.describe SchoolBell::Store::NoticeStore, "saving the same notice again" do
  include_context "with a notice store"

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
end
