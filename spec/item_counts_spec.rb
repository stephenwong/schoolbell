# frozen_string_literal: true

require "date"
require "spec_helper"
require_relative "../lib/item_counts"

RSpec.describe SchoolBell::ItemCounts do
  let(:today) { Date.new(2026, 10, 15) }

  describe ".notice_past?" do
    it "returns true when end_date (or start_date if end_date blank) is before today" do
      expect(described_class.notice_past?({ start_date: "2026-10-14" }, today: today)).to be(true)
      expect(described_class.notice_past?({ start_date: "2026-10-10", end_date: "2026-10-14" }, today: today))
        .to be(true)
      expect(described_class.notice_past?({ start_date: "2026-10-10", end_date: "2026-10-15" }, today: today))
        .to be(false)
      expect(described_class.notice_past?({ start_date: "2026-10-15" }, today: today)).to be(false)
      expect(described_class.notice_past?({ start_date: "" }, today: today)).to be(false)
    end

    it "never calls an event past when its dates are missing or can't be read" do
      rows = {
        "no dates" => {},
        "blank dates" => { start_date: "", end_date: "  " },
        "unreadable start" => { start_date: "not-a-date" },
        "unreadable end" => { start_date: "2026-10-01", end_date: "2026-13-40" }
      }

      expect(rows.transform_values { |notice| described_class.notice_past?(notice, today: today) })
        .to eq(rows.transform_values { false })
    end

    it "reads string keys" do
      expect(described_class.notice_past?({ "start_date" => "2026-10-14" }, today: today)).to be(true)
    end
  end

  describe ".partition_by_year_groups" do
    let(:items) do
      [
        { title: "All", year_groups: ["Whole School"] },
        { title: "Y3", year_groups: ["Year 3"] },
        { title: "Y6", year_groups: ["Year 6"] }
      ]
    end

    it "returns all items as matching when default_year_groups is empty or show_all is true" do
      expect(described_class.partition_by_year_groups(items, default_year_groups: [])).to eq([items, []])
      expect(described_class.partition_by_year_groups(items, default_year_groups: ["Year 3"], show_all: true))
        .to eq([items, []])
    end

    it "partitions items into matching and hidden other-year records" do
      matching, hidden = described_class.partition_by_year_groups(items, default_year_groups: ["Year 3"])
      expect(matching.map { |i| i[:title] }).to eq(%w[All Y3])
      expect(hidden.map { |i| i[:title] }).to eq(["Y6"])
    end
  end

  describe ".notice_tab_counts" do
    let(:notices) do
      [
        { status: "pending", start_date: "2026-10-20", year_groups: ["Year 3"],
          action_required: true, needs_review: true },
        { status: "approved", start_date: "2026-10-21", year_groups: ["Whole School"], action_required: false },
        { status: "skipped", start_date: "2026-10-22", year_groups: ["Year 3"] },
        { status: "pending", start_date: "2026-10-23", year_groups: ["Year 6"], action_required: true },
        { status: "pending", start_date: "2026-10-10", year_groups: ["Year 3"] },
        { status: "merged", start_date: "2026-10-20", year_groups: ["Year 3"] }
      ]
    end

    it "counts non-merged notices scoped to default_year_groups" do
      counts = described_class.notice_tab_counts(notices, today: today, default_year_groups: ["Year 3"])
      expect(counts).to eq(
        upcoming: 2, pending: 1, approved: 1, skipped: 1, past: 1,
        todo: 1, todo_done: 0, review_count: 1, active_count: 2, clearable: 1, skippable: 1
      )
    end

    it "leaves skipped events that are still in Google Calendar out of what Clear skipped deletes" do
      linked = { status: "skipped", start_date: "2026-10-22", cal_event_id: "cal-1", sync_status: "synced" }
      detached = linked.merge(sync_status: "detached")
      expect(described_class.notice_tab_counts([linked, detached], today: today)).to include(skipped: 2, clearable: 1)
    end

    it "counts an undated event or an unknown status as upcoming, under no status" do
      odd = [{ status: "pending", start_date: nil }, { "status" => "synced", "start_date" => "2026-10-20" }]

      expect(described_class.notice_tab_counts(odd, today: today))
        .to include(upcoming: 2, active_count: 2, pending: 1, approved: 0, skipped: 0, past: 0)
    end

    it "includes all year groups when show_all is true" do
      counts = described_class.notice_tab_counts(notices, today: today, default_year_groups: ["Year 3"], show_all: true)
      expect(counts).to eq(
        upcoming: 3, pending: 2, approved: 1, skipped: 1, past: 1,
        todo: 2, todo_done: 0, review_count: 1, active_count: 3, clearable: 1, skippable: 2
      )
    end
  end

  describe ".routine_tab_counts" do
    let(:routines) do
      [
        { status: "pending", year_groups: ["Year 3"] },
        { status: "synced", year_groups: ["Whole School"] },
        { status: "skipped", year_groups: ["Year 3"] },
        { status: "pending", year_groups: ["Year 6"] }
      ]
    end

    it "counts active (non-skipped), pending, synced, and skipped routines scoped to default_year_groups" do
      counts = described_class.routine_tab_counts(routines, default_year_groups: ["Year 3"])
      expect(counts).to eq(active: 2, pending: 1, synced: 1, skipped: 1)
    end

    it "counts a routine with no status as pending" do
      expect(described_class.routine_tab_counts([{ "title" => "Band" }]))
        .to eq(active: 1, pending: 1, synced: 0, skipped: 0)
    end
  end

  describe ".newsletter_yield" do
    let(:notices) do
      [
        { newsletter_sha256: "sha-1", status: "pending", start_date: "2026-10-20", year_groups: ["Year 3"] },
        { newsletter_sha256: "sha-1", status: "approved", start_date: "2026-10-21", year_groups: ["Whole School"] },
        { newsletter_sha256: "sha-1", status: "pending", start_date: "2026-10-10", year_groups: ["Year 3"] },
        { newsletter_sha256: "sha-1", status: "pending", start_date: "2026-10-22", year_groups: ["Year 6"] },
        { newsletter_sha256: "sha-1", status: "merged", start_date: "2026-10-20", year_groups: ["Year 3"] },
        { newsletter_sha256: nil, status: "pending", start_date: "2026-10-20", year_groups: ["Year 3"] }
      ]
    end
    let(:routines) do
      [
        { newsletter_sha256: "sha-1", status: "pending", year_groups: ["Year 3"] },
        { newsletter_sha256: "sha-1", status: "skipped", year_groups: ["Year 3"] },
        { newsletter_sha256: "sha-1", status: "pending", year_groups: ["Year 6"] },
        { newsletter_sha256: nil, status: "pending", year_groups: ["Year 3"] }
      ]
    end

    it "groups by newsletter SHA with family year-group filter, past bucket, and other_years counts" do
      grouped = described_class.newsletter_yield(
        notices, routines, today: today, default_year_groups: ["Year 3"]
      )
      expect(grouped.keys).to eq(["sha-1"])
      expect(grouped["sha-1"][:events]).to eq(
        total: 3, pending: 1, approved: 1, skipped: 0, past: 1, other_years: 1
      )
      expect(grouped["sha-1"][:routines]).to eq(
        total: 2, pending: 1, synced: 0, skipped: 1, other_years: 1
      )
    end

    it "keeps newsletters apart and counts an unknown status in the total only" do
      grouped = described_class.newsletter_yield(
        [{ "newsletter_sha256" => "sha-1", "status" => "synced" },
         { "newsletter_sha256" => "sha-2", "status" => "pending" }],
        [{ "newsletter_sha256" => "sha-1", "status" => nil },
         { "newsletter_sha256" => "sha-2", "status" => "approved" }]
      )

      expect(grouped.transform_values { |entry| entry.values.map { |counts| counts.slice(:total, :pending) } })
        .to eq("sha-1" => [{ total: 1, pending: 0 }, { total: 1, pending: 1 }],
               "sha-2" => [{ total: 1, pending: 1 }, { total: 1, pending: 0 }])
    end
  end
end
