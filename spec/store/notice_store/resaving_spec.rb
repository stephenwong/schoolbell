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

    it "keeps details_updated until the calendar has the new details" do
      approve_notice("fp-enrich", cal_event_id: "gcal-1")
      notices.upsert("fp-enrich", { title: "Sports Day", location: "Top Oval" })
      notices.update_sync("fp-enrich", status: "skipped")

      expect(notices.update_sync("fp-enrich", status: "approved")[:details_updated]).to be(true)

      cleared = notices.update_sync("fp-enrich", status: "approved", cal_event_id: "gcal-1", sync_status: "updated")
      expect(cleared[:details_updated]).to be(false)
    end

    it "marks an event that is skipped but still in the calendar, for when a parent brings it back" do
      approve_notice("fp-enrich", cal_event_id: "gcal-1")
      notices.update_sync("fp-enrich", status: "skipped")

      expect(notices.upsert("fp-enrich", { title: "Sports Day", location: "Top Oval" }))
        .to include(status: "skipped", details_updated: true)
    end
  end

  describe "keeping a parent's edits" do
    let(:extracted) do
      { title: "Swimming Carnival", start_date: "2026-11-12", end_date: "2026-11-13", start_time: "09:00",
        end_time: "14:00", location: "Pool", year_groups: ["Year 3", "Year 4"], deadline: "2026-11-05",
        action_required: "Return the note" }
    end

    before { notices.upsert("fp-edited", extracted) }

    def edit(**changes)
      notices.update_fields("fp-edited", extracted.merge(changes))
    end

    it "keeps every field a parent changed or cleared when the newsletter is scanned again" do
      changes = { title: "Swim Carnival", end_date: nil, start_time: "08:30", end_time: nil,
                  location: "Aquatic Centre", year_groups: ["Year 3"], deadline: nil, action_required: false }
      edit(**changes)

      expect(notices.upsert("fp-edited", extracted)).to include(changes)
    end

    it "takes a later action text when the parent only left Action needed unticked" do
      notices.upsert("fp-plain", extracted.merge(action_required: nil))
      notices.update_fields("fp-plain", extracted.merge(action_required: false, location: "Hall"))

      expect(notices.upsert("fp-plain", extracted.merge(action_required: "Bring a coin")))
        .to include(action_required: "Bring a coin", location: "Hall")
    end

    it "keeps an end time a parent typed when an older newsletter with another start time is scanned last" do
      late = { start_time: "18:00", end_time: "20:00", end_date: nil }
      notices.upsert("fp-late", extracted.merge(late, issued_on: "2026-10-05"))
      notices.update_fields("fp-late", extracted.merge(late, end_time: "20:30"))
      notices.upsert("fp-late", extracted.merge(late, start_time: nil, issued_on: "2026-10-19"))

      older = notices.upsert("fp-late", extracted.merge(late, start_time: "17:30", issued_on: "2026-10-12"))
      expect(older[:end_time]).to eq("20:30")
    end

    it "still takes new details for the fields the parent left alone" do
      edit(location: "Aquatic Centre")

      updated = notices.upsert("fp-edited", extracted.merge(start_time: "10:00", location: "Oval"))

      expect(updated).to include(start_time: "10:00", location: "Aquatic Centre")
    end

    it "does not call an added event updated when only the parent's own changes differ" do
      edit(start_time: "08:30")
      approve_notice("fp-edited", cal_event_id: "gcal-1")

      expect(notices.upsert("fp-edited", extracted)[:details_updated]).to be(false)
    end

    it "keeps a start time the parent typed when the newsletter then lists only the date" do
      edit(start_time: "08:30")

      saved = notices.upsert("fp-edited", extracted.merge(start_time: nil, end_time: nil, all_day: true))

      expect(saved).to include(start_time: "08:30", all_day: false)
    end

    it "keeps an event all day when the parent made it so" do
      edit(all_day: true)

      expect(notices.upsert("fp-edited", extracted)[:all_day]).to be(true)
    end

    it "counts the values chosen when merging as the parent's edits" do
      notices.upsert("fp-other", extracted.merge(title: "Swimming Carnival K-6"))
      notices.merge_batch(["fp-other"], "fp-edited", field_overrides: { location: "Aquatic Centre" })

      expect(notices.upsert("fp-edited", extracted)[:location]).to eq("Aquatic Centre")
    end

    { "has no place" => nil, "has the same place" => "Aquatic Centre" }.each do |description, place|
      it "keeps the place a parent typed after merging it into an event that #{description}" do
        edit(location: "Aquatic Centre")
        notices.upsert("fp-kept", title: "Swim Gala", start_date: "2026-11-12", location: place)
        notices.merge_into("fp-edited", "fp-kept")

        expect(notices.upsert("fp-edited", extracted.merge(deadline: "2026-11-06")))
          .to include(fingerprint: "fp-kept", location: "Aquatic Centre", deadline: "2026-11-06")
      end
    end

    it "keeps what a parent typed on both merged events, but not a place that the kept event didn't take" do
      edit(location: "Aquatic Centre", deadline: "2026-11-04")
      notices.upsert("fp-kept", extracted.merge(deadline: nil))
      notices.update_fields("fp-kept", start_time: "08:30")
      notices.merge_into("fp-edited", "fp-kept")

      expect(notices.upsert("fp-kept", extracted.merge(location: "Gym")))
        .to include(start_time: "08:30", deadline: "2026-11-04", location: "Gym")
    end
  end

  describe "combining what two mentions say" do
    let(:carnival) do
      { title: "Swimming Carnival", start_date: "2026-11-12", start_time: "14:00", end_time: "15:00", all_day: false }
    end

    def saved_twice(first, second)
      notices.upsert("fp-twice", first)
      approve_notice("fp-twice", cal_event_id: "gcal-1")
      notices.upsert("fp-twice", second)
    end

    it "keeps the time when a later mention gives only the date" do
      updated = saved_twice(carnival, carnival.merge(start_time: nil, end_time: nil, all_day: true))
      expect(updated).to include(start_time: "14:00", end_time: "15:00", all_day: false, details_updated: false)
    end

    it "takes a new start time together with its own end time, or none" do
      expect(saved_twice(carnival, carnival.merge(start_time: "13:00", end_time: nil)))
        .to include(start_time: "13:00", end_time: nil, details_updated: true)
      expect(saved_twice(carnival, carnival.merge(end_time: "15:30")))
        .to include(start_time: "14:00", end_time: "15:30")
    end

    it "never ends before it starts, even next to a time the parent changed" do
      notices.upsert("fp-twice", carnival)
      notices.update_fields("fp-twice", carnival.merge(end_time: "15:15"))

      expect(notices.upsert("fp-twice", carnival.merge(start_time: "16:00", end_time: "17:00")))
        .to include(start_time: "16:00", end_time: nil)
    end

    it "leaves out an end that belongs to a start the parent has changed" do
      notices.upsert("fp-moved", title: "Assembly", start_date: "2027-03-01", start_time: "14:00")
      notices.update_fields("fp-moved", start_date: "2027-03-03", start_time: "13:00")

      saved = notices.upsert("fp-moved", title: "Assembly", start_date: "2027-03-01", end_date: "2027-03-05",
                                         start_time: "14:00", end_time: "15:00")

      expect(saved).to include(start_date: "2027-03-03", end_date: nil, start_time: "13:00", end_time: nil)
      notices.update_fields("fp-moved", start_time: nil)
      expect(notices.upsert("fp-moved", title: "Assembly", start_time: "14:00", end_time: "15:00"))
        .to include(start_time: nil, end_time: nil)
    end

    it "stays for every child when a later mention names one year" do
      updated = saved_twice(carnival.merge(year_groups: []), carnival.merge(year_groups: ["Year 3"]))
      expect(updated).to include(year_groups: [], details_updated: false)
    end

    it "keeps one label for a year group that is written two ways" do
      updated = saved_twice(carnival.merge(year_groups: ["Yr 3", "Whole School"]),
                            carnival.merge(year_groups: ["Year 3", "K-6"]))
      expect(updated).to include(year_groups: ["Yr 3", "Whole School"], details_updated: false)
    end

    it "does not call an event updated because it moved to another section" do
      updated = saved_twice(carnival.merge(section_name: "Dates"), carnival.merge(section_name: "From the Principal"))
      expect(updated).to include(section_name: "From the Principal", details_updated: false)
    end

    it "stops asking for a review once the event is added" do
      notices.upsert("fp-twice", carnival.merge(needs_review: true))
      expect(approve_notice("fp-twice", cal_event_id: "gcal-1")[:needs_review]).to be(false)
      expect(notices.upsert("fp-twice", carnival.merge(needs_review: true))[:needs_review]).to be(false)
      expect(notices.upsert("fp-twice", carnival.merge(needs_review: true, location: "Pool"))).to include(
        location: "Pool", needs_review: false
      )
    end

    it "stops asking for a review of one that an earlier version added with the mark still on" do
      notices.upsert("fp-twice", carnival.merge(needs_review: true, status: "approved"))

      expect(notices.upsert("fp-twice", carnival.merge(needs_review: false))[:needs_review]).to be(false)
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

    it "retains more than MAX_MENTIONS SHAs: the main one and the latest 19" do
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
      expect(capped[:newsletter_sha256s].last).to eq("sha-21")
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
