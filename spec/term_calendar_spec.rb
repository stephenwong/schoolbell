# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/term_calendar"

RSpec.describe SchoolBell::TermCalendar do
  describe ".week_group_for" do
    it "resolves NSW school term and week number" do
      group = described_class.week_group_for("2026-10-19")
      expect(group[:key]).to eq("2026-10-19")
      expect(group[:label]).to eq("Term 4 · Week 2")
      expect(group[:date_range]).to eq("19–25 Oct")
    end

    it "handles mid-week dates and Sunday boundaries in the same Monday–Sunday week" do
      wednesday = described_class.week_group_for("2026-10-21")
      sunday = described_class.week_group_for("2026-10-25")

      expect(wednesday[:key]).to eq("2026-10-19")
      expect(sunday[:key]).to eq("2026-10-19")
      expect(wednesday[:label]).to eq("Term 4 · Week 2")
      expect(sunday[:label]).to eq("Term 4 · Week 2")
    end

    it "formats cross-month week ranges cleanly" do
      group = described_class.week_group_for("2026-09-30")
      expect(group[:key]).to eq("2026-09-28")
      expect(group[:date_range]).to eq("28 Sep – 4 Oct")
    end

    it "labels gaps between terms in a known year as School Holidays" do
      group = described_class.week_group_for("2026-07-08")
      expect(group[:key]).to eq("2026-07-06")
      expect(group[:label]).to eq("School Holidays")
      expect(group[:date_range]).to eq("6–12 Jul")
    end

    it "falls back to Week of D Mon for unmapped years" do
      group = described_class.week_group_for("2030-05-15")
      expect(group[:key]).to eq("2030-05-13")
      expect(group[:label]).to eq("Week of 13 May")
      expect(group[:date_range]).to eq("13–19 May")
    end

    it "returns Date TBC for blank or invalid dates" do
      expect(described_class.week_group_for(nil)).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("")).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("not-a-date")).to eq(key: "tbd", label: "Date TBC", date_range: "")
    end
  end
end
