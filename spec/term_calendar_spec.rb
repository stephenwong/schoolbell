# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/term_calendar"
require_relative "support/invalid_utf8"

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

    it "maps 2030 dates now that the NSW table extends to 2030" do
      group = described_class.week_group_for("2030-05-15")
      expect(group[:key]).to eq("2030-05-13")
      expect(group[:label]).to eq("Term 2 · Week 3")
      expect(group[:date_range]).to eq("13–19 May 2030")
    end

    it "falls back to Week of D Mon for unmapped years" do
      group = described_class.week_group_for("2035-05-15")
      expect(group[:key]).to eq("2035-05-14")
      expect(group[:label]).to eq("Week of 14 May")
      expect(group[:date_range]).to eq("14–20 May 2035")
    end

    it "returns Date TBC for blank or invalid dates" do
      expect(described_class.week_group_for(nil)).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("")).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("not-a-date")).to eq(key: "tbd", label: "Date TBC", date_range: "")
    end

    it "recovers a valid date with a trailing invalid UTF-8 byte instead of raising" do
      bad_utf8 = invalid_utf8("2026-10-21\xFF")

      group = nil
      expect { group = described_class.week_group_for(bad_utf8) }.not_to raise_error
      expect(group[:key]).to eq("2026-10-19")
      expect(group[:label]).to eq("Term 4 · Week 2")
    end

    it "returns Date TBC without raising for unrecoverable invalid-encoding garbage" do
      garbage = invalid_utf8("\xFF\xFE")

      group = nil
      expect { group = described_class.week_group_for(garbage) }.not_to raise_error
      expect(group).to eq(key: "tbd", label: "Date TBC", date_range: "")
    end
  end

  describe ".newsletter_week_key" do
    it "prefers the heading date over the effective newsletter_date" do
      record = { newsletter_heading_date: "2026-12-08", newsletter_date: "2026-12-20" }

      expect(described_class.newsletter_week_key(record)).to eq("2026-12-07")
    end

    it "falls back to the effective newsletter_date when the heading date is absent or malformed" do
      expect(described_class.newsletter_week_key({ newsletter_date: "2026-10-21" })).to eq("2026-10-19")
      expect(described_class.newsletter_week_key({ newsletter_heading_date: "not-a-date",
                                                   newsletter_date: "2026-10-21" })).to eq("2026-10-19")
    end

    it "reads string-keyed records and returns nil for missing or tbd dates" do
      expect(described_class.newsletter_week_key({ "newsletter_date" => "2026-10-21" })).to eq("2026-10-19")
      expect(described_class.newsletter_week_key({})).to be_nil
      expect(described_class.newsletter_week_key({ newsletter_heading_date: nil,
                                                   newsletter_date: nil })).to be_nil
    end
  end

  describe ".value_for and .routine_value (#143)" do
    it "reads symbol keys first and falls back to string keys" do
      expect(described_class.value_for({ status: "ok" }, :status)).to eq("ok")
      expect(described_class.value_for({ "status" => "ok" }, :status)).to eq("ok")
      expect(described_class.value_for({ status: false, "status" => "ok" }, :status)).to eq("ok")
      expect(described_class.routine_value({ "status" => "ok" }, :status)).to eq("ok")
    end

    it "returns nil for missing keys and records that do not answer []" do
      expect(described_class.value_for({}, :status)).to be_nil
      expect(described_class.value_for(Object.new, :status)).to be_nil
      expect(described_class.routine_value(Object.new, :status)).to be_nil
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

    it "scrubs invalid bytes before parsing (BINARY-labelled and frozen inputs included)" do
      binary = invalid_utf8("2026-10-21\xFF", encoding: Encoding::BINARY)
      frozen_bad = invalid_utf8("2026-10-21\xFF", freeze: true)

      expect(described_class.parse_iso_date(binary)).to eq(Date.new(2026, 10, 21))
      expect(described_class.parse_iso_date(frozen_bad)).to eq(Date.new(2026, 10, 21))
      expect(described_class.parse_iso_date("2026-13-40")).to be_nil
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

  describe "NSW_TERMS data" do
    it "covers 2025-2030 in contiguous years" do
      expect(described_class::NSW_TERMS.keys.sort).to eq((2025..2030).to_a)
    end

    it "has four sequential, non-overlapping terms per year" do
      terms = described_class::NSW_TERMS.sort.flat_map { |_year, entries| entries }
      expect(terms.map { |t| t[:term] }).to eq([1, 2, 3, 4] * 6)
      terms.each_cons(2) do |prev, nxt|
        expect(prev[:start]).to be < prev[:finish]
        expect(prev[:finish]).to be < nxt[:start]
      end
      expect(terms.last[:start]).to be < terms.last[:finish]
    end
  end

  describe "demo fixture coverage" do
    let(:sample_events) do
      JSON.parse(File.read(File.expand_path("../data/sample_extracted.json", __dir__)))["events"]
    end

    it "resolves every demo event to an NSW table group (term week, school holidays, or date TBC)" do
      sample_events.each do |event|
        group = described_class.week_group_for(event["start_date"])
        if event["start_date"].nil?
          # Deliberate visual-coverage fixture: the undated photo-day event.
          expect(group[:label]).to eq("Date TBC")
        else
          # School Holidays is likewise deliberate: the skipped coding-club event.
          expect(group[:label]).to match(/\A(?:Term \d · Week \d+|School Holidays)\z/), event["start_date"]
          expect(group[:date_range]).not_to be_empty
        end
      end
    end

    it "maps the 2030 demo dates to the expected NSW term weeks" do
      expect(described_class.week_group_for("2030-09-26")[:label]).to eq("Term 3 · Week 10")
      expect(described_class.week_group_for("2030-10-14"))
        .to eq(key: "2030-10-14", label: "Term 4 · Week 1", date_range: "14–20 Oct 2030")
      expect(described_class.week_group_for("2025-09-19")[:label]).to eq("Term 3 · Week 9")
    end
  end

  describe ".term_group_for" do
    let(:today) { Date.new(2026, 11, 2) }

    def group_for(routine, **kwargs)
      kwargs[:today] ||= today
      described_class.term_group_for(routine, **kwargs)
    end

    it "groups by explicit term and year in the label" do
      expect(group_for({ effective_label: "Term 2 2027" })).to eq(
        key: "term-2027-2", label: "Term 2 · 2027", date_range: "26 Apr – 2 Jul 2027",
        current: false, sort_key: [0, "2027-04-26", 2]
      )
    end

    it "takes the year from routine dates when the label omits it and flags the current term" do
      routine = { effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18" }
      expect(group_for(routine)).to eq(
        key: "term-2026-4", label: "Term 4 · 2026", date_range: "12 Oct – 18 Dec 2026",
        current: true, sort_key: [0, "2026-10-12", 4]
      )
    end

    it "keeps a dateless term label in its own undated group" do
      expect(group_for({ effective_label: "Term 2" })).to eq(
        key: "term-2", label: "Term 2", date_range: "", current: false, sort_key: [1, "", 2]
      )
    end

    it "derives the term from start_date when there is no label term" do
      routine = { start_date: "2026-04-22", end_date: "2026-07-03" }
      expect(group_for(routine)).to eq(
        key: "term-2026-2", label: "Term 2 · 2026", date_range: "20 Apr – 3 Jul 2026",
        current: false, sort_key: [0, "2026-04-20", 2]
      )
    end

    it "derives the term from in-term dates even with a custom label" do
      routine = { effective_label: "Weekly", start_date: "2026-04-22", end_date: "2026-07-03" }
      expect(group_for(routine)[:key]).to eq("term-2026-2")
      expect(group_for(routine)[:date_range]).to eq("20 Apr – 3 Jul 2026")
    end

    it "puts holiday-gap dates with no label in the no-term group" do
      routine = { start_date: "2026-07-06", end_date: "2026-07-10" }
      expect(group_for(routine)).to eq(
        key: "no-term", label: "No term set", date_range: "6–10 Jul 2026",
        current: false, sort_key: [3, "", 0]
      )
    end

    it "groups subset labels under the full term range" do
      routine = { effective_label: "Term 4, Weeks 5 to 10", start_date: "2026-11-09", end_date: "2026-12-18" }
      expect(group_for(routine)).to eq(
        key: "term-2026-4", label: "Term 4 · 2026", date_range: "12 Oct – 18 Dec 2026",
        current: true, sort_key: [0, "2026-10-12", 4]
      )
    end

    it "lets the label term win when dates fall in a different term" do
      routine = { effective_label: "Term 4", start_date: "2026-04-22", end_date: "2026-07-03" }
      expect(group_for(routine)[:key]).to eq("term-2026-4")
      expect(group_for(routine)[:date_range]).to eq("12 Oct – 18 Dec 2026")
    end

    it "groups custom labels by their text" do
      expect(group_for({ effective_label: "Weekly swimming" })).to eq(
        key: "label-weekly swimming", label: "Weekly swimming", date_range: "",
        current: false, sort_key: [2, "weekly swimming", 0]
      )
    end

    it "flags current for custom groups when today is inside the routine dates" do
      routine = { effective_label: "Holiday Club", start_date: "2026-07-06", end_date: "2026-07-10" }
      group = group_for(routine, today: Date.new(2026, 7, 8))
      expect(group[:current]).to be(true)
      expect(group[:date_range]).to eq("6–10 Jul 2026")
    end

    it "formats cross-year routine ranges with both years" do
      routine = { effective_label: "Club", start_date: "2026-12-30", end_date: "2027-01-05" }
      expect(group_for(routine)[:date_range]).to eq("30 Dec 2026 – 5 Jan 2027")
    end

    it "handles an explicit year with no table entry" do
      expect(group_for({ effective_label: "Term 2 2035" })).to eq(
        key: "term-2035-2", label: "Term 2 · 2035", date_range: "",
        current: false, sort_key: [0, "2035-01-01", 2]
      )
    end

    it "takes the year from the date inside the labeled term when dates span a year boundary" do
      routine = { effective_label: "Term 1", start_date: "2026-12-30", end_date: "2027-02-05" }
      expect(group_for(routine)).to eq(
        key: "term-2027-1", label: "Term 1 · 2027", date_range: "1 Feb – 9 Apr 2027",
        current: false, sort_key: [0, "2027-02-01", 1]
      )
    end

    it "does not raise on a routine with invalid-encoding dates" do
      bad_start = invalid_utf8("2026-10-12\xFF")
      routine = { effective_label: "Term 4", start_date: bad_start }

      group = nil
      expect { group = group_for(routine) }.not_to raise_error
      expect(group[:key]).to eq("term-2026-4")
    end

    it "scrubs invalid UTF-8 in effective_label before stripping (#81 residual)" do
      bad_label = invalid_utf8("Weekly\xFF swimming")
      frozen_bad = invalid_utf8("Term 4\xFF", freeze: true)
      term_routine = { effective_label: frozen_bad, start_date: "2026-10-12", end_date: "2026-12-18" }

      group = nil
      expect { group = group_for({ effective_label: bad_label }) }.not_to raise_error
      expect(group).to eq(
        key: "label-weekly swimming", label: "Weekly swimming", date_range: "",
        current: false, sort_key: [2, "weekly swimming", 0]
      )
      expect { group = group_for(term_routine) }.not_to raise_error
      expect(group[:key]).to eq("term-2026-4")
    end

    it "accepts string-keyed routines" do
      routine = { "effective_label" => "Term 3", "start_date" => "2026-07-20", "end_date" => "2026-09-25" }
      expect(group_for(routine)[:key]).to eq("term-2026-3")
      expect(group_for(routine)[:date_range]).to eq("20 Jul – 25 Sep 2026")
    end

    it "takes the year from end_date when the label omits it and no date falls inside the labeled term" do
      routine = { effective_label: "Term 4", end_date: "2026-04-22" }

      expect(group_for(routine)).to eq(
        key: "term-2026-4", label: "Term 4 · 2026", date_range: "12 Oct – 18 Dec 2026",
        current: true, sort_key: [0, "2026-10-12", 4]
      )
    end

    it "puts dates from an unmapped year with no label in the no-term group" do
      routine = { start_date: "2035-05-15", end_date: "2035-05-16" }

      expect(group_for(routine)).to eq(
        key: "no-term", label: "No term set", date_range: "15–16 May 2035",
        current: false, sort_key: [3, "", 0]
      )
    end

    it "treats a routine that does not answer [] as having no term information" do
      expect(group_for(Object.new)).to eq(
        key: "no-term", label: "No term set", date_range: "",
        current: false, sort_key: [3, "", 0]
      )
    end

    it "orders sort keys chronologically with undated, custom, then no-term buckets" do
      routines = [
        { effective_label: "Term 2" },
        { start_date: "2026-07-06", end_date: "2026-07-10" },
        { effective_label: "Term 1 2027" },
        { effective_label: "Weekly swimming" },
        { effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18" },
        { effective_label: "Term 1 2026" }
      ]

      sorted_keys = routines.sort_by { |r| group_for(r)[:sort_key] }
                            .map { |r| group_for(r)[:key] }

      expect(sorted_keys).to eq(
        ["term-2026-1", "term-2026-4", "term-2027-1", "term-2", "label-weekly swimming", "no-term"]
      )
    end
  end
end
