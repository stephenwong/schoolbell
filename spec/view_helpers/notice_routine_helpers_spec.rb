# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/view_helpers"
require_relative "../support/view_helpers_context"

RSpec.describe SchoolBell::ViewHelpers do
  include_context "view helpers"

  describe "#event_icon_for" do
    it "picks matching Risograph icons for school event categories and falls back cleanly" do
      expect(helper.event_icon_for(title: "Zone Athletics Carnival", section_name: "Sport"))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Stage 2 Zoo Excursion"))
        .to match(%r{\A/images/icons/excursion\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Book Fair Afternoon"))
        .to match(%r{\A/images/icons/book\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Pupil Free Day"))
        .to match(%r{\A/images/icons/holiday\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Canteen Pizza Day"))
        .to match(%r{\A/images/icons/canteen\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Christmas Carols & Awards"))
        .to match(%r{\A/images/icons/celebration\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "P&C Meeting", section_name: "Community"))
        .to match(%r{\A/images/icons/community\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "General Reminder"))
        .to match(%r{\A/images/icons/general\.svg\?v=[0-9a-f]{12}\z})
    end

    it "prefers allowlisted category icon and falls back to keyword rules for unknown categories" do
      expect(helper.event_icon_for({ title: "Walkathon", category: "sport" }))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for({ title: "Walkathon", category: "../evil" }))
        .to match(%r{\A/images/icons/general\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for({ title: "Swimming Carnival", category: nil }))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
    end

    it "accepts string-keyed records (#101)" do
      expect(helper.event_icon_for({ "title" => "Walkathon", "category" => "sport" }))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for({ "title" => "Zoo Excursion", "section_name" => "" }))
        .to match(%r{\A/images/icons/excursion\.svg\?v=[0-9a-f]{12}\z})
    end
  end

  describe "#date_tile_tone" do
    it "assigns coral/marigold/teal tones, marigold for pending, hash only outside the map" do
      expect(helper.date_tile_tone(title: "Excursion", action_required: true)).to eq("coral")
      expect(helper.date_tile_tone(title: "Book Fair", needs_review: true)).to eq("marigold")
      expect(helper.date_tile_tone(title: "Carnival", status: "approved")).to eq("teal")
      expect(helper.date_tile_tone(title: "Carnival", status: "pending")).to eq("marigold")
      expect(%w[teal marigold coral]).to include(helper.date_tile_tone(title: "Assembly"))
    end
  end

  describe "#page_title" do
    def title_for(path)
      helper.request = Struct.new(:path).new(path)
      helper.page_title
    end

    it "names the section with the longest segment winning, plain SchoolBell otherwise" do
      expect(title_for("/demo/routines")).to eq("Routines · SchoolBell")
      expect(title_for("/events")).to eq("Events · SchoolBell")
      expect(title_for("/settings")).to eq("Settings · SchoolBell")
      expect(title_for("/auth/login")).to eq("SchoolBell")
    end
  end

  describe "#notice_action_required?" do
    it "treats truthy nonblank values as required and nil/false/blank as not required" do
      expect(helper.notice_action_required?(action_required: true)).to be(true)
      expect(helper.notice_action_required?(action_required: "Return slip")).to be(true)
      expect(helper.notice_action_required?(action_required: "  ")).to be(false)
      expect(helper.notice_action_required?(action_required: false)).to be(false)
      expect(helper.notice_action_required?(action_required: nil)).to be(false)
    end
  end

  describe "#sort_notices_by_date" do
    it "sorts notices latest-first by start_date, then start_time and title, placing missing dates last" do
      notices = [
        { title: "Step-Up", start_date: "2026-12-14", start_time: nil },
        { title: "Mass", start_date: "2026-12-10", start_time: "09:30" },
        { title: "TBD Event", start_date: nil, start_time: nil },
        { title: "Assembly", start_date: "2026-12-14", start_time: "09:00" },
        { title: "Craft", start_date: "2026-12-09", start_time: nil }
      ]

      sorted = helper.sort_notices_by_date(notices)
      expect(sorted.map { |n| n[:title] }).to eq(["Step-Up", "Assembly", "Mass", "Craft", "TBD Event"])
    end
  end

  describe "#notice_card_data_attrs" do
    it "returns shared data attributes for active and skipped notice cards" do
      notice = {
        status: "pending",
        start_date: "2026-09-18",
        start_time: "09:00",
        year_groups: ["Year 3", "Year 4"],
        action_required: "Sign permission note",
        needs_review: true,
        all_day: true
      }

      expect(helper.notice_card_data_attrs(notice)).to eq(
        "data-status" => "pending",
        "data-start-date" => "2026-09-18",
        "data-end-date" => "",
        "data-start-time" => "09:00",
        "data-year-groups" => "Year 3|Year 4",
        "data-action-required" => "true",
        "data-needs-review" => "true",
        "data-all-day" => "true",
        "data-week-key" => "2026-09-14",
        "data-week-label" => "Term 3 · Week 9",
        "data-week-range" => "14–20 Sep 2026"
      )
    end

    it "includes data-end-date when provided" do
      expect(helper.notice_card_data_attrs(status: "pending", start_date: "2026-09-18", end_date: "2026-09-20"))
        .to include("data-start-date" => "2026-09-18", "data-end-date" => "2026-09-20")
    end

    it "normalizes missing optional fields" do
      expect(helper.notice_card_data_attrs(status: "skipped", start_date: nil, start_time: nil)).to eq(
        "data-status" => "skipped",
        "data-start-date" => "",
        "data-end-date" => "",
        "data-start-time" => "",
        "data-year-groups" => "all",
        "data-action-required" => "false",
        "data-needs-review" => "false",
        "data-all-day" => "false",
        "data-week-key" => "tbd",
        "data-week-label" => "Date TBC",
        "data-week-range" => ""
      )
    end
  end

  describe "#notice_past?" do
    let(:today) { Date.new(2026, 9, 15) }

    it "returns false when both end_date and start_date are blank" do
      expect(helper.notice_past?({ start_date: nil, end_date: nil }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "", end_date: "  " }, today: today)).to be(false)
    end

    it "compares end_date (falling back to start_date) against today" do
      expect(helper.notice_past?({ start_date: "2026-09-14" }, today: today)).to be(true)
      expect(helper.notice_past?({ start_date: "2026-09-15" }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "2026-09-16" }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "2026-09-10", end_date: "2026-09-15" }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "2026-09-10", end_date: "2026-09-14" }, today: today)).to be(true)
    end

    it "returns false for unparseable effective dates instead of treating them as past" do
      expect(helper.notice_past?({ start_date: "not-a-date" }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "2026-09-10", end_date: "2026-13-40" }, today: today)).to be(false)
    end
  end

  describe "#sort_routines_by_term" do
    it "sorts chronologically by term group, then title, placing undated/custom/no-term last" do
      routines = [
        { title: "Zulu", effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18" },
        { title: "Last", start_date: "2026-07-06", end_date: "2026-07-10" },
        { title: "Mid", effective_label: "Term 2" },
        { title: "Alpha", effective_label: "Term 1 2026" },
        { title: "Beta", effective_label: "Weekly swimming" },
        { title: "Next", effective_label: "Term 1 2027" }
      ]

      expect(helper.sort_routines_by_term(routines).map { |r| r[:title] })
        .to eq(%w[Alpha Zulu Next Mid Beta Last])
    end

    it "breaks ties within a term group by title" do
      routines = [
        { title: "Band", effective_label: "Term 2 2026" },
        { title: "Art", effective_label: "Term 2 2026" }
      ]

      expect(helper.sort_routines_by_term(routines).map { |r| r[:title] }).to eq(%w[Art Band])
    end
  end

  describe "#routine_card_data_attrs" do
    it "exposes the term group for divider rebuilding" do
      routine = { status: "pending", effective_label: "Term 4",
                  start_date: "2026-10-12", end_date: "2026-12-18" }

      expect(helper.routine_card_data_attrs(routine, today: Date.new(2026, 11, 2))).to eq(
        "data-routine-status" => "pending",
        "data-year-groups" => "all",
        "data-term-key" => "term-2026-4",
        "data-term-label" => "Term 4 · 2026",
        "data-term-range" => "12 Oct – 18 Dec 2026",
        "data-term-current" => "true",
        "data-term-sort-key" => "0|2026-10-12|4",
        "data-needs-review" => "false"
      )
    end

    it "normalizes routines with no term information" do
      attrs = helper.routine_card_data_attrs({}, today: Date.new(2026, 11, 2))

      expect(attrs).to include(
        "data-routine-status" => "pending",
        "data-term-key" => "no-term",
        "data-term-label" => "No term set",
        "data-term-current" => "false",
        "data-term-sort-key" => "3||0"
      )
    end
  end

  describe "server title sort (#125)" do
    it "orders equal date/time titles case-insensitively" do
      notices = [
        { title: "Bake sale", start_date: "2026-12-14", start_time: "09:00" },
        { title: "art show", start_date: "2026-12-14", start_time: "09:00" }
      ]
      expect(helper.sort_notices_by_date(notices).map { |n| n[:title] }).to eq(["art show", "Bake sale"])
    end
  end

  describe "#notice_tab_counts" do
    let(:today) { Date.new(2026, 9, 15) }

    it "buckets upcoming notices by status and counts all past notices together" do
      notices = [
        { status: "pending", start_date: "2026-09-20" },
        { status: "approved", start_date: "2026-09-15" },
        { status: "skipped", start_date: "2026-09-22" },
        { status: "pending", start_date: nil },
        { status: "pending", start_date: "2026-09-10" },
        { status: "skipped", start_date: "2026-09-01" },
        { status: "approved", start_date: "2026-09-05", end_date: "2026-09-16" }
      ]

      expect(helper.notice_tab_counts(notices, today: today)).to eq(
        upcoming: 4,
        pending: 2,
        approved: 2,
        skipped: 1,
        past: 2,
        action_count: 0,
        review_count: 0,
        active_count: 4
      )
    end

    it "excludes merged notices and counts unknown upcoming statuses toward upcoming only" do
      notices = [
        { status: "merged", start_date: "2026-09-20" },
        { status: "synced", start_date: "2026-09-21" }
      ]

      expect(helper.notice_tab_counts(notices, today: today)).to eq(
        upcoming: 1,
        pending: 0,
        approved: 0,
        skipped: 0,
        past: 0,
        action_count: 0,
        review_count: 0,
        active_count: 1
      )
    end
  end

  describe "string-keyed records (#19)" do
    let(:today) { Date.new(2026, 9, 15) }

    it "reads notice_past? dates from string keys" do
      expect(helper.notice_past?({ "start_date" => "2026-09-14" }, today: today)).to be(true)
      expect(helper.notice_past?({ "start_date" => "2026-09-16" }, today: today)).to be(false)
      expect(helper.notice_past?({ "start_date" => "2026-09-10", "end_date" => "2026-09-15" },
                                 today: today)).to be(false)
    end

    it "buckets notice_tab_counts statuses and dates from string keys" do
      notices = [
        { "status" => "pending", "start_date" => "2026-09-20" },
        { "status" => "skipped", "start_date" => "2026-09-22" },
        { "status" => "pending", "start_date" => "2026-09-10" }
      ]

      expect(helper.notice_tab_counts(notices, today: today)).to eq(
        upcoming: 1, pending: 1, approved: 0, skipped: 1, past: 1,
        action_count: 0, review_count: 0, active_count: 1
      )
    end

    it "breaks sort_routines_by_term title ties from string keys" do
      routines = [
        { "title" => "Band", "effective_label" => "Term 2 2026" },
        { "title" => "Art", "effective_label" => "Term 2 2026" }
      ]

      expect(helper.sort_routines_by_term(routines).map { |r| r["title"] || r[:title] }).to eq(%w[Art Band])
    end

    it "sorts string-keyed notices by date, then time and title via notice_sort_key" do
      notices = [
        { "title" => "TBD Event", "start_date" => nil, "start_time" => nil },
        { "title" => "Mass", "start_date" => "2026-12-10", "start_time" => "09:30" },
        { "title" => "Assembly", "start_date" => "2026-12-14", "start_time" => "09:00" }
      ]

      expect(helper.sort_notices_by_date(notices).map { |n| n["title"] }).to eq(["Assembly", "Mass", "TBD Event"])
    end
  end
end
