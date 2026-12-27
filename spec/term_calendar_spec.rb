# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/term_calendar"
require_relative "support/invalid_utf8"

RSpec.describe SchoolBell::TermCalendar do
  describe ".week_group_for" do
    it "gives each date the Monday of its week, its school heading and the days it covers" do
      groups = {
        "2026-10-19" => ["2026-10-19", "Term 4 · Week 2", "19–25 Oct 2026"],
        "2026-10-21" => ["2026-10-19", "Term 4 · Week 2", "19–25 Oct 2026"],
        "2026-10-25" => ["2026-10-19", "Term 4 · Week 2", "19–25 Oct 2026"],
        "2026-09-30" => ["2026-09-28", "School Holidays", "28 Sep – 4 Oct 2026"],
        "2025-12-30" => ["2025-12-29", "School Holidays", "29 Dec 2025 – 4 Jan 2026"],
        "2026-07-08" => ["2026-07-06", "School Holidays", "6–12 Jul 2026"],
        "2025-09-19" => ["2025-09-15", "Term 3 · Week 9", "15–21 Sep 2025"],
        "2030-05-15" => ["2030-05-13", "Term 2 · Week 3", "13–19 May 2030"],
        "2030-09-26" => ["2030-09-23", "Term 3 · Week 10", "23–29 Sep 2030"],
        "2030-10-14" => ["2030-10-14", "Term 4 · Week 1", "14–20 Oct 2030"],
        "2035-05-15" => ["2035-05-14", "Week of 14 May", "14–20 May 2035"]
      }

      seen = groups.keys.to_h do |date|
        [date, described_class.week_group_for(date).values_at(:key, :label, :date_range)]
      end

      expect(seen).to eq(groups)
    end

    it "returns Date TBC for blank or invalid dates" do
      expect(described_class.week_group_for(nil)).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("")).to eq(key: "tbd", label: "Date TBC", date_range: "")
      expect(described_class.week_group_for("not-a-date")).to eq(key: "tbd", label: "Date TBC", date_range: "")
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

  describe ".issue_date" do
    [
      ["next year's intake", "Kindergarten 2027 Orientation", "2026-11-10", "2026-11-10"],
      ["next year's intake beside a term", "Term 4 Week 5 - Kindergarten 2027 Orientation", "2026-11-10", "2026-10-12"],
      ["last year's intake issue", "Term 4 Week 5 - Kindergarten 2027 Orientation", "2027-05-20", "2026-10-12"],
      ["the intake year before the term", "Kindergarten 2027 Orientation - Term 4 2026", "2027-01-12", "2026-10-12"],
      ["a later term's year", "Term 4 Week 10 - Term 1 2027 start dates", "2027-01-12", "2026-10-12"],
      ["a postcode", "Wattle Grove Primary School NSW 2077", "2026-11-10", "2026-11-10"],
      ["a postcode before the term", "Wattle Grove Primary School NSW 2077 Term 4 Week 5", "2027-01-12", "2026-10-12"],
      ["a postcode like a year", "Wattle Grove Primary School NSW 2029, Term 4 Week 5", "2027-01-12", "2026-10-12"],
      ["a postcode after a comma", "Wattle Grove Primary School NSW, 2029 Term 4 Week 5", "2027-01-12", "2026-10-12"],
      ["a postcode like a past year", "Wattle Grove Primary School NSW 2010 Term 4 Week 5", "2026-11-10", "2026-10-12"],
      ["this year and no term", "Newsletter December 2026", "2026-12-10", "2026-12-10"],
      ["a term scanned months later", "Term 4 Week 9", "2027-05-20", "2026-10-12"],
      ["a term from years ago", "Term 4 Week 8 (2026)", "2030-06-02", "2026-10-12"],
      ["a term about to start", "Term 1 2027 Newsletter", "2026-12-10", "2026-12-10"],
      ["a term months ahead", "Term 2 2027 Sport Program", "2026-12-24", "2026-12-24"]
    ].each do |description, title, today, expected|
      it "reads a title with #{description}" do
        expect(described_class.issue_date(title: title, today: Date.iso8601(today))).to eq(Date.iso8601(expected))
      end
    end
  end

  describe ".order_date" do
    def order_date(heading, printed: nil)
      described_class.order_date(printed: printed, heading: heading, today: Date.new(2026, 11, 27))&.iso8601
    end

    it "takes the printed date, else the week of the term in the heading, else nothing" do
      expect(order_date("Term 4 Week 8", printed: "2026-12-01")).to eq("2026-12-01")
      expect(order_date("Term 4 Week 8")).to eq("2026-11-30")
      expect(order_date("Term 1, Week 2 - 2026")).to eq("2026-02-02")
      expect(order_date("Term 4 Week 8 - Term 1 2027 start dates")).to eq("2026-11-30")
      expect(["Term 4 News", "Week 8 News", nil].map { |heading| order_date(heading) }).to eq([nil, nil, nil])
    end

    it "gives no date to an issue that would come out next year" do
      expect(order_date("Term 1 Week 8")).to be_nil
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
      expect(described_class.parse_iso_date(invalid_utf8("\xFF\xFE"))).to be_nil
    end
  end

  describe ".resolve_term_dates" do
    it "resolves term label and NSW start/end dates from newsletter title" do
      resolved = described_class.resolve_term_dates(
        newsletter_title: "Wattle Grove Primary School — Term 4 Week 9 eNewsletter",
        on: Date.new(2026, 12, 8)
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
        on: Date.new(2026, 2, 9)
      )

      expect(resolved).to eq(
        effective_label: "Term 2",
        start_date: "2027-04-29",
        end_date: "2027-07-02"
      )
    end

    it "returns nil when neither label nor newsletter title mentions a term" do
      resolved = described_class.resolve_term_dates(
        effective_label: "Weekly",
        newsletter_title: "Wattle Grove News",
        on: Date.new(2026, 2, 9)
      )

      expect(resolved).to be_nil
    end

    it "returns label with nil dates when year is not in NSW_TERMS" do
      resolved = described_class.resolve_term_dates(
        newsletter_title: "Term 2 2035 Newsletter",
        on: Date.new(2035, 5, 1)
      )

      expect(resolved).to eq(effective_label: "Term 2", start_date: nil, end_date: nil)
    end

    [
      ["the term under way", "Term 4", Date.new(2026, 12, 8), "2026-10-12"],
      ["the term that ends today", "Term 4", Date.new(2026, 12, 18), "2026-10-12"],
      ["next year's term once this year's has ended", "Term 1", Date.new(2026, 12, 8), "2027-02-03"],
      ["the coming term during the holidays", "Term 1", Date.new(2027, 1, 12), "2027-02-03"]
    ].each do |description, label, date, expected_start|
      it "reads a term without a year as #{description}" do
        expect(described_class.resolve_term_dates(effective_label: label, on: date)[:start_date]).to eq(expected_start)
      end
    end

    def dates_for(label, date: Date.new(2027, 4, 6))
      described_class.resolve_term_dates(effective_label: label, newsletter_title: "Term 1 Week 11", on: date)
                     .values_at(:start_date, :end_date)
    end

    it "covers every term the label names, not the newsletter's own term" do
      {
        "Terms 2 and 3" => %w[2027-04-29 2027-09-24], "Term 2 & Term 3" => %w[2027-04-29 2027-09-24],
        "Terms 2 – 4" => %w[2027-04-29 2027-12-17], "Terms 2, 3, and 4" => %w[2027-04-29 2027-12-17],
        "Semester 1" => %w[2027-02-03 2027-07-02], "Semester 2 2028" => %w[2028-07-24 2028-12-21],
        "All year" => %w[2027-02-03 2027-12-17], "Every term" => %w[2027-02-03 2027-12-17],
        "All year 2028" => %w[2028-01-31 2028-12-21],
        "Term Two" => %w[2027-04-29 2027-07-02], "T2 and T3" => %w[2027-04-29 2027-09-24],
        "Term2 and Term3" => %w[2027-04-29 2027-09-24], "Terms2 and 3" => %w[2027-04-29 2027-09-24],
        "Second semester" => %w[2027-07-20 2027-12-17], "Sem 2" => %w[2027-07-20 2027-12-17],
        "Third term" => %w[2027-07-20 2027-09-24], "Semester One" => %w[2027-02-03 2027-07-02],
        "Terms two and three" => %w[2027-04-29 2027-09-24], "Terms two, three and four" => %w[2027-04-29 2027-12-17],
        "Terms two and three, one lesson" => %w[2027-04-29 2027-09-24],
        "Semesters 1 and 2" => %w[2027-02-03 2027-12-17], "Terms 2 and 3, one lesson" => %w[2027-04-29 2027-09-24],
        "Terms 2 and 3, 4:15pm" => %w[2027-04-29 2027-09-24], "Terms 2 and 3, 4.15pm" => %w[2027-04-29 2027-09-24]
      }.each { |label, dates| expect(dates_for(label)).to eq(dates), label }
    end

    it "follows a summer sport from Term 4 into the next year" do
      expected = %w[2026-10-12 2027-04-09]

      expect(dates_for("Terms 4 and 1", date: Date.new(2026, 10, 20))).to eq(expected)
      expect(dates_for("Terms 4 and 1", date: Date.new(2027, 2, 10))).to eq(expected)
      ["Term 4 2026 to Term 1 2027", "Term 4, 2026 – Term 1, 2027", "Term 4 (2026) and Term 1 (2027)"].each do |label|
        expect(dates_for(label)).to eq(expected), label
      end
      ["Term 4 and Term 1 2027", "Terms 4 and 1 2026", "Terms 4 and 1 2026/2027"].each do |label|
        expect(dates_for(label, date: Date.new(2026, 10, 20))).to eq(expected), label
      end
      expect(dates_for("Terms 4 and 1 2026/2027", date: Date.new(2026, 2, 5))).to eq(expected)
    end

    it "gives no dates when the named terms have a gap between them" do
      expect(dates_for("Terms 1 and 4")).to eq([nil, nil])
    end

    it "does not read a date or a week as another term" do
      ["Term 2 - 4 May", "Term 2 - 2027"].each do |label|
        expect(dates_for(label)).to eq(%w[2027-04-29 2027-07-02]), label
      end
      expect(dates_for("Term 2, Weeks 3 to 4")).to eq(%w[2027-05-10 2027-05-21])
    end
  end

  it "starts a routine on the first day children attend, not on a staff-only day" do
    dates = { "Term 1" => "2027-02-03", "Term 2" => "2027-04-29", "Term 3" => "2027-07-20", "Term 4" => "2027-10-11" }
    dates.each do |label, first_day|
      resolved = described_class.resolve_term_dates(effective_label: "#{label} 2027")
      expect(resolved[:start_date]).to eq(first_day), label
    end
    { "2025" => "2025-02-06", "2026" => "2026-02-02" }.each do |year, first_day|
      resolved = described_class.resolve_term_dates(effective_label: "Term 1 #{year}")
      expect(resolved[:start_date]).to eq(first_day), year
    end
  end

  describe "week numbers" do
    # From the department's planners for 2025 and 2026, which count from the week
    # staff return: https://education.nsw.gov.au (Key Dates Planner, Term Planner).
    it "numbers each week as schools do" do
      labels = {
        "2025-01-31" => "Term 1 · Week 1", "2025-02-03" => "Term 1 · Week 2", "2025-04-11" => "Term 1 · Week 11",
        "2026-01-27" => "Term 1 · Week 1", "2026-02-02" => "Term 1 · Week 2", "2026-04-02" => "Term 1 · Week 10",
        "2027-01-28" => "Term 1 · Week 1", "2027-02-03" => "Term 1 · Week 2", "2027-04-27" => "Term 2 · Week 1",
        "2027-01-22" => "School Holidays", "2027-04-23" => "School Holidays"
      }

      seen = labels.keys.to_h { |date| [date, described_class.week_group_for(date)[:label]] }

      expect(seen).to eq(labels)
    end
  end

  describe ".school_day? and .next_school_day" do
    it "knows when children are at school, and when they next are" do
      days = {
        "a term day" => ["2026-11-10", true, "2026-11-10"],
        "a weekend in term" => ["2026-11-14", false, "2026-11-16"],
        "the last day of term" => ["2026-09-25", true, "2026-09-25"],
        "the first weekday after term" => ["2026-09-28", false, "2026-10-12"],
        "the weekend after term" => ["2026-09-26", false, "2026-10-12"],
        "a staff-only day" => ["2027-04-27", false, "2027-04-29"],
        "the day children start" => ["2027-04-29", true, "2027-04-29"],
        "New Year" => ["2027-01-01", false, "2027-02-03"],
        "the summer before New Year" => ["2026-12-21", false, "2027-02-03"],
        "the last holiday in the table" => ["#{described_class::NSW_TERMS.keys.max}-12-23", false, nil],
        "a year outside the table" => ["2099-01-01", true, nil],
        "a weekend outside the table" => ["2099-01-03", false, nil]
      }

      seen = days.transform_values do |iso, *|
        date = Date.iso8601(iso)
        [iso, described_class.school_day?(date), described_class.next_school_day(date)&.iso8601]
      end

      expect(seen).to eq(days)
    end
  end

  describe "NSW_TERMS data" do
    it "has four sequential, non-overlapping terms in each of a run of years" do
      years = described_class::NSW_TERMS.keys.sort
      terms = described_class::NSW_TERMS.sort.flat_map { |_year, entries| entries }
      expect(years).to eq((years.first..years.last).to_a)
      expect(terms.map { |t| t[:term] }).to eq([1, 2, 3, 4] * years.size)
      terms.each_cons(2) do |prev, nxt|
        expect(prev[:start]).to be < prev[:finish]
        expect(prev[:finish]).to be < nxt[:start]
      end
      expect(terms).to all(satisfy { |t| t[:children_start].between?(t[:start], t[:start] + 7) })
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
  end

  describe ".term_group_for" do
    let(:today) { Date.new(2026, 11, 2) }

    def group_for(routine, **kwargs)
      kwargs[:today] ||= today
      described_class.term_group_for(routine, **kwargs)
    end

    it "puts each routine under a term heading, with that term's dates and whether it is now" do
      full_term_four = ["term-2026-4", "Term 4 · 2026", "12 Oct – 18 Dec 2026", true]
      no_term = ["no-term", "No term set", "", false]
      rows = {
        "term and year in the label" =>
          [{ effective_label: "Term 2 2027" }, ["term-2027-2", "Term 2 · 2027", "27 Apr – 2 Jul 2027", false]],
        "year from the dates" =>
          [{ effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18" }, full_term_four],
        "term with no date" => [{ effective_label: "Term 2" }, ["term-2", "Term 2", "", false]],
        "term from the start date" =>
          [{ start_date: "2026-04-22", end_date: "2026-07-03" },
           ["term-2026-2", "Term 2 · 2026", "20 Apr – 3 Jul 2026", false]],
        "custom label with in-term dates" =>
          [{ effective_label: "Weekly", start_date: "2026-04-22", end_date: "2026-07-03" },
           ["term-2026-2", "Term 2 · 2026", "20 Apr – 3 Jul 2026", false]],
        "holiday dates with no label" => [{ start_date: "2026-07-06", end_date: "2026-07-10" }, no_term],
        "some weeks of a term" =>
          [{ effective_label: "Term 4, Weeks 5 to 10", start_date: "2026-11-09", end_date: "2026-12-18" },
           full_term_four],
        "label over dates in another term" =>
          [{ effective_label: "Term 4", start_date: "2026-04-22", end_date: "2026-07-03" }, full_term_four],
        "custom label" =>
          [{ effective_label: "Weekly swimming" }, ["label-weekly swimming", "Weekly swimming", "", false]],
        "year with no term dates" =>
          [{ effective_label: "Term 2 2035" }, ["term-2035-2", "Term 2 · 2035", "", false]],
        "dates across new year" =>
          [{ effective_label: "Term 1", start_date: "2026-12-30", end_date: "2027-02-05" },
           ["term-2027-1", "Term 1 · 2027", "28 Jan – 9 Apr 2027", false]],
        "string keys" =>
          [{ "effective_label" => "Term 3", "start_date" => "2026-07-20", "end_date" => "2026-09-25" },
           ["term-2026-3", "Term 3 · 2026", "20 Jul – 25 Sep 2026", false]],
        "year from an end date outside the term" =>
          [{ effective_label: "Term 4", end_date: "2026-04-22" }, full_term_four],
        "dates in a year with no term dates" => [{ start_date: "2035-05-15", end_date: "2035-05-16" }, no_term],
        "not a record" => [Object.new, no_term]
      }

      seen = rows.transform_values do |routine, _|
        group_for(routine).values_at(:key, :label, :date_range, :current)
      end

      expect(seen).to eq(rows.transform_values(&:last))
    end

    # Several routines can share one of these headings, each with its own dates.
    it "gives groups without known term dates none of their own" do
      ["Holiday Club", nil, "Term 2 2035"].each do |label|
        routine = { effective_label: label, start_date: "2026-07-06", end_date: "2026-07-10" }
        expect(group_for(routine, today: Date.new(2026, 7, 8))).to include(date_range: "", current: false)
      end
    end

    it "lists a routine that covers several terms under the one it is in now" do
      routine = { effective_label: "Terms 2 and 3", start_date: "2027-04-29", end_date: "2027-09-24" }
      { Date.new(2027, 4, 6) => "term-2027-2", Date.new(2027, 5, 10) => "term-2027-2",
        Date.new(2027, 8, 2) => "term-2027-3", Date.new(2027, 7, 10) => "term-2027-2" }.each do |date, key|
        expect(group_for(routine, today: date)[:key]).to eq(key), date.iso8601
      end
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

    it "orders sort keys chronologically with undated, custom, then no-term buckets" do
      routines = [
        { effective_label: "Term 2" },
        { effective_label: "Term 1" },
        { effective_label: "Term 2 2035" },
        { start_date: "2026-07-06", end_date: "2026-07-10" },
        { effective_label: "Term 1 2027" },
        { effective_label: "Weekly swimming" },
        { effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18" },
        { effective_label: "Term 1 2026" }
      ]

      # The page carries these too: undated terms are one bucket, ahead of custom labels.
      expect(group_for({ effective_label: "Term 2" })[:sort_key]).to eq([1, "", 2])

      sorted_keys = routines.sort_by { |r| group_for(r)[:sort_key] }
                            .map { |r| group_for(r)[:key] }

      expect(sorted_keys).to eq(
        ["term-2026-1", "term-2026-4", "term-2027-1", "term-2035-2", "term-1", "term-2", "label-weekly swimming",
         "no-term"]
      )
    end
  end
end
