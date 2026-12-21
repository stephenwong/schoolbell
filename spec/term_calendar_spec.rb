# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/term_calendar"

RSpec.describe SchoolBell::TermCalendar do
  describe ".week_group_for" do
    it "resolves NSW school term and week number" do
      group = described_class.week_group_for("2026-10-19")
      expect(group[:key]).to eq("2026-10-19")
      expect(group[:label]).to eq("Term 4 · Week 2")
      expect(group[:date_range]).to eq("19–25 Oct 2026")
    end

    it "handles mid-week dates and Sunday boundaries in the same Monday–Sunday week" do
      wednesday = described_class.week_group_for("2026-10-21")
      sunday = described_class.week_group_for("2026-10-25")

      expect(wednesday[:key]).to eq("2026-10-19")
      expect(sunday[:key]).to eq("2026-10-19")
      expect(wednesday[:label]).to eq("Term 4 · Week 2")
      expect(sunday[:label]).to eq("Term 4 · Week 2")
    end

    it "formats cross-month week ranges cleanly with the year" do
      group = described_class.week_group_for("2026-09-30")
      expect(group[:key]).to eq("2026-09-28")
      expect(group[:date_range]).to eq("28 Sep – 4 Oct 2026")
    end

    it "formats cross-year week ranges with both years" do
      group = described_class.week_group_for("2025-12-30")
      expect(group[:key]).to eq("2025-12-29")
      expect(group[:date_range]).to eq("29 Dec 2025 – 4 Jan 2026")
    end

    it "labels gaps between terms in a known year as School Holidays" do
      group = described_class.week_group_for("2026-07-08")
      expect(group[:key]).to eq("2026-07-06")
      expect(group[:label]).to eq("School Holidays")
      expect(group[:date_range]).to eq("6–12 Jul 2026")
    end

    it "falls back to Week of D Mon for unmapped years" do
      group = described_class.week_group_for("2030-05-15")
      expect(group[:key]).to eq("2030-05-13")
      expect(group[:label]).to eq("Week of 13 May")
      expect(group[:date_range]).to eq("13–19 May 2030")
    end

    it "returns Date TBC for blank or invalid dates" do
      expect(described_class.week_group_for(nil)).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("")).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("not-a-date")).to eq(key: "tbd", label: "Date TBC", date_range: "")
    end
  end

  describe ".parse_iso_date and .monday_of" do
    it "parses valid dates and returns nil for invalid values" do
      expect(described_class.parse_iso_date("2026-10-21")).to eq(Date.new(2026, 10, 21))
      expect(described_class.parse_iso_date(" 2026-10-21 ")).to eq(Date.new(2026, 10, 21))
      expect(described_class.parse_iso_date(nil)).to be_nil
      expect(described_class.parse_iso_date("")).to be_nil
      expect(described_class.parse_iso_date("not-a-date")).to be_nil
      expect(described_class.monday_of(Date.new(2026, 10, 21))).to eq(Date.new(2026, 10, 19))
    end
  end

  describe ".resolve_term_dates" do
    it "resolves term label and NSW start/end dates from newsletter title" do
      resolved = described_class.resolve_term_dates(
        newsletter_title: "Wattle Grove Primary School — Term 4 Week 9 eNewsletter",
        fallback_year: 2026
      )

      expect(resolved).to eq(
        effective_label: "Term 4",
        start_date: "2026-10-12",
        end_date: "2026-12-18"
      )
    end

    it "prefers explicit term and year in effective_label over newsletter title" do
      resolved = described_class.resolve_term_dates(
        effective_label: "Term 2 2027",
        newsletter_title: "Term 1 2026 Newsletter",
        fallback_year: 2026
      )

      expect(resolved).to eq(
        effective_label: "Term 2",
        start_date: "2027-04-26",
        end_date: "2027-07-02"
      )
    end

    it "returns nil when neither label nor newsletter title mentions a term" do
      resolved = described_class.resolve_term_dates(
        effective_label: "Weekly",
        newsletter_title: "Wattle Grove News",
        fallback_year: 2026
      )

      expect(resolved).to be_nil
    end

    it "returns label with nil dates when year is not in NSW_TERMS" do
      resolved = described_class.resolve_term_dates(
        newsletter_title: "Term 2 2035 Newsletter",
        fallback_year: 2035
      )

      expect(resolved).to eq(effective_label: "Term 2", start_date: nil, end_date: nil)
    end
  end
end
