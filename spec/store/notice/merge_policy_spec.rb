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
