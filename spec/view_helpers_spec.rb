# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/view_helpers"

RSpec.describe SchoolBell::ViewHelpers do
  subject(:helper) do
    Class.new do
      include SchoolBell::ViewHelpers

      attr_accessor :request
    end.new
  end

  describe "#format_date_parts and #format_short_date" do
    it "formats valid ISO dates and falls back cleanly on blank or invalid dates" do
      expect(helper.format_date_parts("2026-09-18")).to eq(month: "SEP", day: "18", weekday: "Fri", year: 2026)
      expect(helper.format_date_parts(nil)).to eq(month: "TBD", day: "—", weekday: "", year: nil)
      expect(helper.format_date_parts("not-a-date")).to eq(month: "TBD", day: "—", weekday: "", year: nil)

      expect(helper.format_short_date("2026-09-16", today: Date.new(2026, 1, 1))).to eq("16 Sep")
      expect(helper.format_short_date("2025-12-15", today: Date.new(2026, 1, 1))).to eq("15 Dec 2025")
      expect(helper.format_short_date("bad")).to eq("bad")
    end
  end

  describe "#format_time_range and #format_clock_time" do
    it "formats all-day, range, single time, midnight, and missing times" do
      expect(helper.format_time_range(all_day: true)).to eq("All day")
      expect(helper.format_time_range(all_day: false, start_time: "08:30", end_time: "15:00"))
        .to eq("8:30 AM – 3:00 PM")
      expect(helper.format_time_range(all_day: false, start_time: "00:15")).to eq("12:15 AM")
      expect(helper.format_time_range(all_day: false, start_time: "12:00")).to eq("12:00 PM")
      expect(helper.format_time_range(all_day: false)).to eq("Time TBC")
      expect(helper.format_clock_time("noon")).to eq("noon")
    end
  end

  describe "#friendly_status, #friendly_sync_status, #friendly_newsletter_status" do
    it "maps known statuses and falls back gracefully" do
      expect(helper.friendly_status("pending")).to eq("To review")
      expect(helper.friendly_status("custom")).to eq("Custom")
      expect(helper.friendly_sync_status("synced")).to eq("In Calendar")
      expect(helper.friendly_sync_status("unsynced")).to be_nil
      expect(helper.friendly_newsletter_status("ok")).to eq("Ready")
      expect(helper.friendly_newsletter_status("failed")).to eq("Couldn't read")
    end
  end

  describe "#collect_year_groups and #notice_year_group_attr" do
    it "always includes Kindergarten and Year 1 to Year 6 plus any extra specific year groups" do
      notices = [
        { year_groups: ["Year 4", "Year 3", "K-6", "Year 7"] },
        { year_groups: [] },
        { year_groups: ["Year 3"] }
      ]
      expect(helper.collect_year_groups(notices)).to eq(
        ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6", "Year 7"]
      )
      expect(helper.notice_year_group_attr(year_groups: [])).to eq("all")
      expect(helper.notice_year_group_attr(year_groups: ["K-6"])).to eq("all")
      expect(helper.notice_year_group_attr(year_groups: ["Year 3", "Year 4"])).to eq("Year 3|Year 4")
    end
  end

  describe "#event_icon_for" do
    it "picks matching Risograph icons for school event categories and falls back cleanly" do
      expect(helper.event_icon_for(title: "Zone Athletics Carnival", section_name: "Sport"))
        .to eq("/images/icons/sport.svg")
      expect(helper.event_icon_for(title: "Stage 2 Zoo Excursion")).to eq("/images/icons/excursion.svg")
      expect(helper.event_icon_for(title: "Book Fair Afternoon")).to eq("/images/icons/book.svg")
      expect(helper.event_icon_for(title: "Pupil Free Day")).to eq("/images/icons/holiday.svg")
      expect(helper.event_icon_for(title: "Canteen Pizza Day")).to eq("/images/icons/canteen.svg")
      expect(helper.event_icon_for(title: "Christmas Carols & Awards")).to eq("/images/icons/celebration.svg")
      expect(helper.event_icon_for(title: "P&C Meeting", section_name: "Community"))
        .to eq("/images/icons/community.svg")
      expect(helper.event_icon_for(title: "General Reminder")).to eq("/images/icons/general.svg")
    end

    it "prefers allowlisted category icon and falls back to keyword rules for unknown categories" do
      expect(helper.event_icon_for({ title: "Walkathon", category: "sport" })).to eq("/images/icons/sport.svg")
      expect(helper.event_icon_for({ title: "Walkathon", category: "../evil" })).to eq("/images/icons/general.svg")
      expect(helper.event_icon_for({ title: "Swimming Carnival", category: nil })).to eq("/images/icons/sport.svg")
    end
  end

  describe "#date_tile_tone" do
    it "assigns coral for action_required, marigold for needs_review, teal for approved, and cycles otherwise" do
      expect(helper.date_tile_tone(title: "Excursion", action_required: true)).to eq("coral")
      expect(helper.date_tile_tone(title: "Book Fair", needs_review: true)).to eq("marigold")
      expect(helper.date_tile_tone(title: "Carnival", status: "approved")).to eq("teal")
      expect(%w[teal marigold coral]).to include(helper.date_tile_tone(title: "Assembly"))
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
        needs_review: true
      }

      expect(helper.notice_card_data_attrs(notice)).to eq(
        "data-status" => "pending",
        "data-start-date" => "2026-09-18",
        "data-end-date" => "",
        "data-start-time" => "09:00",
        "data-year-groups" => "Year 3|Year 4",
        "data-action-required" => "true",
        "data-needs-review" => "true",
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
  end

  describe "#week_group_for" do
    it "delegates to the NSW term calendar" do
      expect(helper.week_group_for("2026-01-28")[:label]).to eq("School Holidays")
      expect(helper.week_group_for("2026-10-19")[:label]).to eq("Term 4 · Week 2")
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
        "data-term-key" => "term-2026-4",
        "data-term-label" => "Term 4 · 2026",
        "data-term-range" => "12 Oct – 18 Dec 2026",
        "data-term-current" => "true",
        "data-term-sort-key" => "0|2026-10-12|4"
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
        past: 2
      )
    end
  end
end
