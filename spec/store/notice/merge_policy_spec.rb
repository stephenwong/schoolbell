# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/store/notice/merge_policy"

RSpec.describe SchoolBell::Store::Notice::MergePolicy do
  it "preserves canonical fields and unions year_groups" do
    existing = {
      title: "Canonical", start_date: "2026-09-20", end_date: "2026-09-21", year_groups: ["Year 3", "Year 4"]
    }
    payload = { title: "New", start_date: "2026-09-22", end_date: nil, year_groups: ["Year 4", "Year 5"] }

    changed = described_class.preserve_canonical_fields!(payload, existing)

    expect(changed).to be(true)
    expect(payload).to include(
      title: "Canonical", start_date: "2026-09-20", end_date: "2026-09-21",
      year_groups: ["Year 3", "Year 4", "Year 5"]
    )
  end

  describe "dates when two mentions of an event are combined" do
    let(:now) { Time.utc(2027, 3, 1) }

    def merged_dates(target, source)
      updates = described_class.build_merge_target_updates(source, target, now)
      target.merge(updates).values_at(:start_date, :end_date)
    end

    def resaved_dates(saved, incoming)
      payload = incoming.dup
      described_class.preserve_canonical_fields!(payload, saved)
      payload.values_at(:start_date, :end_date)
    end

    it "fills in a missing end date from a mention with the same start" do
      one_day = { start_date: "2027-03-10", end_date: nil }
      three_days = { start_date: "2027-03-10", end_date: "2027-03-12" }

      expect(merged_dates(one_day, three_days)).to eq(%w[2027-03-10 2027-03-12])
      expect(resaved_dates(one_day, three_days)).to eq(%w[2027-03-10 2027-03-12])
    end

    it "takes both dates when only the other mention has them" do
      undated = { start_date: "", end_date: nil }
      dated = { start_date: "2027-03-10", end_date: "2027-03-11" }

      expect(merged_dates(undated, dated)).to eq(%w[2027-03-10 2027-03-11])
      expect(resaved_dates(undated, dated)).to eq(%w[2027-03-10 2027-03-11])
    end

    it "never adds an end date that belongs to a different start" do
      one_day = { start_date: "2027-03-10", end_date: nil }
      other_week = { start_date: "2027-03-17", end_date: "2027-03-19" }

      expect(merged_dates(one_day, other_week)).to eq(["2027-03-10", nil])
      expect(resaved_dates(one_day, other_week)).to eq(["2027-03-10", nil])
    end

    it "never adds an end that belongs to a start the parent has changed" do
      moved = { start_date: "2027-03-10", start_time: "13:00", edited_fields: %w[start_date start_time] }
      other = { start_date: "2027-03-01", end_date: "2027-03-12", start_time: "14:00", end_time: "15:00" }

      updates = described_class.build_merge_target_updates(other, moved, now)

      expect(moved.merge(updates)).to include(start_date: "2027-03-10", end_date: nil, start_time: "13:00")
      expect(moved.merge(updates)[:end_time]).to be_nil
    end

    it "marks an added event as updated when a merge gives it an end date" do
      updates = described_class.build_merge_target_updates(
        { start_date: "2027-03-10", end_date: "2027-03-12" }, { start_date: "2027-03-10", status: "approved" }, now
      )

      expect(updates[:details_updated]).to be(true)
    end
  end

  describe "times and years when two events are merged" do
    def merged(target, source)
      target.merge(described_class.build_merge_target_updates(source, target, Time.utc(2027, 3, 1)))
    end

    it "takes an end time only from an event that starts at the same time" do
      no_end = { start_time: "14:00", end_time: nil }

      expect(merged(no_end, { start_time: "09:00", end_time: "10:00" })).to include(no_end)
      expect(merged(no_end, { start_time: "14:00", end_time: "15:00" })).to include(end_time: "15:00")
      expect(merged({ start_time: nil, end_time: nil }, { start_time: "09:00", end_time: "10:00" }))
        .to include(start_time: "09:00", end_time: "10:00")
    end

    it "is for every child when either event names no years" do
      expect(merged({ year_groups: ["Year 3"] }, { year_groups: [] })[:year_groups]).to eq([])
      expect(merged({ year_groups: [] }, { year_groups: ["Year 3"] })[:year_groups]).to eq([])
      expect(merged({ year_groups: ["Year 3"] }, { year_groups: ["Yr 3", "Year 4"] })[:year_groups])
        .to eq(["Year 3", "Year 4"])
    end

    it "keeps K-6, without calling it an update, when the other event names no years" do
      target = { status: "approved", year_groups: ["K-6"] }
      expect(merged(target, { year_groups: [] })).to include(target)
      expect(merged(target, { year_groups: [] })).not_to have_key(:details_updated)
    end

    it "does not count another section heading as an update" do
      target = { status: "approved", section_name: nil, year_groups: ["Year 3"] }
      updates = described_class.build_merge_target_updates({ section_name: "Dates", year_groups: ["Year 3"] }, target,
                                                           Time.utc(2027, 3, 1))
      expect(updates).to include(section_name: "Dates")
      expect(updates).not_to have_key(:details_updated)
    end
  end

  it "leaves a parent's edits alone when merging another event in" do
    target = { start_date: "2027-03-10", end_date: nil, location: nil, year_groups: ["Year 3"],
               edited_fields: %w[end_date location year_groups] }
    source = { start_date: "2027-03-10", end_date: "2027-03-12", location: "Hall", year_groups: ["Year 4"] }

    updates = described_class.build_merge_target_updates(source, target, Time.utc(2027, 3, 1))

    expect(target.merge(updates)).to include(target)
  end

  it "preserves blank enrichable fields and action_required precedence" do
    existing = {
      start_time: "09:00", location: "Hall", action_required: true, deadline: "2026-09-01"
    }
    payload = {
      start_time: "", location: " ", action_required: "Return slip", deadline: "2026-09-02"
    }

    changed = described_class.preserve_blank_enrichable_fields!(payload, existing)

    expect(changed).to be(true)
    expect(payload).to include(
      start_time: "09:00", location: "Hall", action_required: "Return slip", deadline: "2026-09-02"
    )
  end

  it "merges context, quote, mentions, and all_day flag for target enrichment" do
    source = {
      title: "Source", start_time: "09:30", source_quote: "A much longer source quote",
      section_name: "Dates", newsletter_sha256: "sha-2", year_groups: ["Year 4"]
    }
    target = {
      title: "Target", all_day: true, source_quote: "Short", section_name: "", newsletter_sha256: "sha-1",
      year_groups: ["Year 3"], status: "approved"
    }

    updates = described_class.build_merge_target_updates(source, target, Time.utc(2026, 5, 1))

    expect(updates[:all_day]).to be(false)
    expect(updates[:start_time]).to eq("09:30")
    expect(updates[:source_quote]).to eq("A much longer source quote")
    expect(updates[:mentions].map { |m| m[:quote] }).to contain_exactly("Short", "A much longer source quote")
    expect(updates[:year_groups]).to eq(["Year 3", "Year 4"])
    expect(updates[:details_updated]).to be(true)
  end

  it "keeps the longer source quote and caps collected mentions" do
    expect(described_class.preferred_source_quote("short", "much longer")).to eq("much longer")
    expect(described_class.preferred_source_quote("longer", "")).to eq("longer")

    primary = { mentions: (1..5).map { |i| { quote: "Primary #{i}" } } }
    secondary = { source_quote: "Secondary quote" }
    mentions = described_class.collect_mentions(primary, secondary)

    expect(mentions.size).to eq(5)
    expect(mentions.first[:quote]).to eq("Primary 1")
  end
end
