# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/app_helpers"
require_relative "../lib/routes/demo_handlers"
require_relative "support/invalid_utf8"
require_relative "support/children_fixtures"

RSpec.describe SchoolBell::AppHelpers do
  subject(:helper) do
    Object.new.tap { |obj| obj.extend(described_class) }
  end

  describe "#sanitize_notice_params" do
    it "clears end_date when earlier than start_date" do
      result = helper.send(:sanitize_notice_params,
                           "title" => "Sports Day",
                           "start_date" => "2026-09-20",
                           "end_date" => "2026-09-18")

      expect(result["end_date"]).to be_nil
    end

    it "clears end_time on same-day events when less than or equal to start_time" do
      result = helper.send(:sanitize_notice_params,
                           "title" => "Assembly",
                           "start_date" => "2026-09-20",
                           "end_date" => "2026-09-20",
                           "start_time" => "10:00",
                           "end_time" => "09:30")
      expect(result["end_time"]).to be_nil

      equal_time = helper.send(:sanitize_notice_params,
                               "title" => "Assembly",
                               "start_date" => "2026-09-20",
                               "start_time" => "10:00",
                               "end_time" => "10:00")
      expect(equal_time["end_time"]).to be_nil
    end

    it "keeps an earlier end_time on multi-day events" do
      result = helper.send(:sanitize_notice_params,
                           "title" => "Camp",
                           "start_date" => "2026-09-20",
                           "end_date" => "2026-09-22",
                           "start_time" => "10:00",
                           "end_time" => "09:30")

      expect(result["end_time"]).to eq("09:30")
    end

    it "strips Unicode BiDi override characters from text fields" do
      result = helper.send(:sanitize_notice_params,
                           "title" => "Hello \u202EWorld\u202C",
                           "start_date" => "2026-09-20",
                           "location" => "Hall \u2066Main\u2069")

      expect(result["title"]).to eq("Hello World")
      expect(result["location"]).to eq("Hall Main")
    end

    it "repeatedly strips nested HTML tags and stray angle brackets" do
      result = helper.send(:sanitize_notice_params,
                           "title" => "<scr<script>ipt>Sports Day",
                           "start_date" => "2026-09-20",
                           "location" => "Hall <img src=x")

      expect(result["title"]).not_to include("<", ">", "<script")
      expect(result["title"]).to eq("iptSports Day")
      expect(result["location"]).to eq("Hall img src=x")
    end
  end

  describe ".demo_status (DemoHandlers)" do
    it "keeps allowed demo statuses and falls back to pending for anything else" do
      expect(SchoolBell::DemoHandlers.demo_status("approved", %w[pending approved skipped])).to eq("approved")
      expect(SchoolBell::DemoHandlers.demo_status("bogus", %w[pending approved skipped])).to eq("pending")
      expect(SchoolBell::DemoHandlers.demo_status(nil, %w[pending approved skipped])).to eq("pending")
    end
  end

  describe "#sanitize_children_params" do
    it "returns no children for non-Array input and skips non-Hash rows" do
      expect(helper.send(:sanitize_children_params, nil)).to eq([])
      expect(helper.send(:sanitize_children_params, "junk")).to eq([])
      expect(helper.send(:sanitize_children_params, { "name" => "Mia" })).to eq([])

      rows = [
        "junk",
        42,
        nil,
        { name: " Mia ", year_group: "Year 3" },
        { "name" => "Jack", "year_group" => "Year 5" },
        { name: "", year_group: "Year 3" },
        { name: "Sam", year_group: "Year 9" }
      ]
      expect(helper.send(:sanitize_children_params, rows)).to eq(TEST_CHILDREN[0, 2])
    end
  end

  describe ".sample_json (DemoHandlers)" do
    it "memoizes the parsed sample fixture shared by demo event/routine templates" do
      expect(SchoolBell::DemoHandlers.sample_json).to be(SchoolBell::DemoHandlers.sample_json)
      expect(SchoolBell::DemoHandlers.sample_json).to include("events", "routines")
    end
  end

  describe "invalid UTF-8 and array year_groups" do
    it "scrubs invalid UTF-8 bytes in form primitives without raising" do
      invalid = invalid_utf8("\xFF")
      result = helper.send(:sanitize_notice_params,
                           "title" => "Book#{invalid} Week",
                           "start_date" => "2026-09-20#{invalid}",
                           "location" => "Hall#{invalid}",
                           "year_groups" => "Year 1#{invalid}, Year 2")

      expect(result["title"]).to eq("Book Week")
      expect(result["start_date"]).to eq("2026-09-20")
      expect(result["location"]).to eq("Hall")
      expect(result["year_groups"]).to eq(["Year 1", "Year 2"])
    end

    it "joins array year_groups with commas instead of Ruby inspect strings" do
      expect(helper.send(:sanitize_year_groups, ["Year 1", "Year 2"])).to eq(["Year 1", "Year 2"])
      expect(helper.send(:sanitize_year_groups, [" Year 3 ", "Year 4, Year 5"])).to eq(["Year 3", "Year 4", "Year 5"])
      expect(helper.send(:sanitize_year_groups, { "0" => "Year 1" })).to eq([])
    end
  end
end
