# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/view_helpers"
require_relative "support/view_helpers_context"
require_relative "support/children_fixtures"

RSpec.describe SchoolBell::ViewHelpers do
  include_context "view helpers"
  include ChildrenFixtures

  describe "#format_date_parts" do
    it "formats a valid ISO date into month, day, weekday, and year" do
      expect(helper.format_date_parts("2026-09-18")).to eq(month: "SEP", day: "18", weekday: "Fri", year: 2026)
    end

    it "falls back to TBD parts for blank or invalid dates" do
      expect(helper.format_date_parts(nil)).to eq(month: "TBD", day: "—", weekday: "", year: nil)
      expect(helper.format_date_parts("not-a-date")).to eq(month: "TBD", day: "—", weekday: "", year: nil)
    end
  end

  describe "#format_short_date" do
    it "omits the year for dates in today's year and includes it otherwise" do
      expect(helper.format_short_date("2026-09-16", today: Date.new(2026, 1, 1))).to eq("16 Sep")
      expect(helper.format_short_date("2025-12-15", today: Date.new(2026, 1, 1))).to eq("15 Dec 2025")
    end

    it "returns the input unchanged for invalid dates" do
      expect(helper.format_short_date("bad")).to eq("bad")
    end
  end

  describe "#format_time_range" do
    it "returns All day for all-day notices" do
      expect(helper.format_time_range(all_day: true)).to eq("All day")
    end

    it "formats a start–end range and single start times including midnight and noon" do
      expect(helper.format_time_range(all_day: false, start_time: "08:30", end_time: "15:00"))
        .to eq("8:30 AM – 3:00 PM")
      expect(helper.format_time_range(all_day: false, start_time: "00:15")).to eq("12:15 AM")
      expect(helper.format_time_range(all_day: false, start_time: "12:00")).to eq("12:00 PM")
    end

    it "says so when only the end is known" do
      expect(helper.format_time_range(all_day: false, end_time: "14:30")).to eq("Until 2:30 PM")
    end

    it "returns Time TBC when no usable times are present" do
      expect(helper.format_time_range(all_day: false)).to eq("Time TBC")
    end

    it "skips malformed clock components instead of fabricating a time (#95)" do
      expect(helper.format_time_range(all_day: false, start_time: "abc:def", end_time: "15:00")).to eq("Until 3:00 PM")
      expect(helper.format_time_range(all_day: false, start_time: "abc:def")).to eq("Time TBC")
    end
  end

  describe "#format_clock_time" do
    it "passes colon-free values through stripped and untouched" do
      expect(helper.format_clock_time("noon")).to eq("noon")
      expect(helper.format_clock_time("  noon  ")).to eq("noon")
    end

    it "formats strict 24-hour clock times with AM/PM" do
      expect(helper.format_clock_time("9:00")).to eq("9:00 AM")
    end

    it "returns nil for malformed colon times instead of fabricating a time (#95)" do
      ["abc:def", "25:99", "12:60", "3:00 PM", "-1:30", "24:00"].each do |bad|
        expect(helper.format_clock_time(bad)).to be_nil, "expected #{bad.inspect} to be nil"
      end
    end
  end

  describe "#friendly_status" do
    it "maps known statuses and capitalizes unknown ones" do
      expect(helper.friendly_status("pending")).to eq("To review")
      expect(helper.friendly_status("custom")).to eq("Custom")
    end
  end

  describe "#friendly_sync_status" do
    it "maps known statuses and returns nil for unknown ones" do
      expect(helper.friendly_sync_status("synced")).to eq("In Calendar")
      expect(helper.friendly_sync_status("updated")).to eq("In Calendar")
      expect(helper.friendly_sync_status("unsynced")).to be_nil
    end
  end

  describe "#friendly_newsletter_status" do
    it "maps known statuses and capitalizes unknown ones" do
      expect(helper.friendly_newsletter_status("ok")).to eq("Ok")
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

  describe "#week_group_for" do
    it "delegates to the NSW term calendar" do
      expect(helper.week_group_for("2026-01-21")[:label]).to eq("School Holidays")
      expect(helper.week_group_for("2026-10-19")[:label]).to eq("Term 4 · Week 2")
    end
  end

  describe "string-keyed records (#101)" do
    let(:children) { TEST_CHILDREN[0, 2] }

    it "badges only matching children for a string-keyed Year 3 record instead of failing open" do
      expect(helper.matching_children_for({ "year_groups" => ["Year 3"] }, children))
        .to eq([TEST_CHILDREN[0]])
      expect(helper.matching_children_for({ "year_groups" => ["Year 3"] },
                                          string_keyed_children([TEST_CHILDREN[0]])))
        .to eq([TEST_CHILDREN[0]])
    end

    it "collects extra year groups and formats tag attrs from string-keyed records" do
      expect(helper.collect_year_groups([{ "year_groups" => ["Year 7"] }]))
        .to include("Year 7")
      expect(helper.notice_year_group_attr({ "year_groups" => ["Year 3", "Year 4"] })).to eq("Year 3|Year 4")
      expect(helper.notice_card_data_attrs({ "status" => "pending", "start_date" => "2026-09-18",
                                             "year_groups" => ["Year 3"] }))
        .to include("data-status" => "pending", "data-year-groups" => "Year 3")
    end

    it "reads year_groups from a non-Hash record that answers [] instead of failing open" do
      record = Object.new
      record.define_singleton_method(:[]) { |key| key == :year_groups ? ["Year 3"] : nil }

      expect(helper.matching_children_for(record, children)).to eq([TEST_CHILDREN[0]])
    end

    it "counts string-keyed notices and routines in newsletter yield" do
      yield_by_sha = helper.group_newsletter_yield(
        [{ "newsletter_sha256" => "sha1", "status" => "pending" }],
        [{ "newsletter_sha256" => "sha1", "status" => "pending" }]
      )
      expect(yield_by_sha["sha1"]).to eq(
        events: { total: 1, pending: 1, approved: 0, skipped: 0, past: 0, other_years: 0 },
        routines: { total: 1, pending: 1, synced: 0, skipped: 0, other_years: 0 }
      )
    end

    it "preserves explicit false/nil values when normalizing keys" do
      expect(helper.notice_action_required?({ "action_required" => false })).to be(false)
      expect(helper.notice_action_required?({ "action_required" => nil })).to be(false)
      expect(helper.date_tile_tone({ "title" => "Assembly", "needs_review" => false, "status" => "approved" }))
        .to eq("teal")
      expect(helper.event_icon_for({ "title" => "General Reminder", "category" => false }))
        .to match(%r{\A/images/icons/general\.svg\?v=[0-9a-f]{12}\z})
    end
  end
end
