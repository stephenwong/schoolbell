# frozen_string_literal: true

require "spec_helper"
require "ingestion/heading_date_parser"

RSpec.describe SchoolBell::Ingestion::HeadingDateParser do
  let(:reference) { Date.new(2026, 12, 22) }

  def parse(heading, ref = reference)
    described_class.parse(heading, reference_date: ref)
  end

  it "parses ordinal day-first headings and ignores trailing term/week wording" do
    expect(parse("Newsletter 24th November, Term 4 Week 7")).to eq("2026-11-24")
    expect(parse("Newsletter 1st December, Term 4 Week 9")).to eq("2026-12-01")
    expect(parse("Newsletter 2nd December")).to eq("2026-12-02")
    expect(parse("Newsletter 3rd December")).to eq("2026-12-03")
    expect(parse("Newsletter 24 November")).to eq("2026-11-24")
  end

  it "parses abbreviated months including Sept" do
    expect(parse("Newsletter 8 Dec, Term 4 Week 9")).to eq("2026-12-08")
    expect(parse("Newsletter 8 Sept")).to eq("2026-09-08")
    expect(parse("Newsletter 8 Sep")).to eq("2026-09-08")
    expect(parse("newsletter 8 december")).to eq("2026-12-08")
  end

  # The "th" in 8<sup>th</sup> arrives with a space before it.
  it "parses a raised ordinal, \"of\" and a full stop after the month" do
    expect(parse("Newsletter 8 th December, Term 4 Week 9")).to eq("2026-12-08")
    expect(parse("Newsletter 8th of December")).to eq("2026-12-08")
    expect(parse("Newsletter 8 of December 2025")).to eq("2025-12-08")
    expect(parse("Newsletter 4 Dec., 2025")).to eq("2025-12-04")
    expect(parse("Newsletter 4 Dec. Term 4")).to eq("2026-12-04")
  end

  it "uses a printed year as-is with no plausibility window" do
    expect(parse("Newsletter 24th November 2026, Term 4 Week 7")).to eq("2026-11-24")
    expect(parse("Newsletter 24th November, 2035")).to eq("2035-11-24")
    expect(parse("Newsletter 24th November 2019")).to eq("2019-11-24")
  end

  it "resolves yearless dates to the most recent occurrence on or before the reference date" do
    expect(parse("Newsletter 24th November", Date.new(2026, 1, 15))).to eq("2025-11-24")
    expect(parse("Newsletter 8th December", Date.new(2027, 1, 3))).to eq("2026-12-08")
    expect(parse("Newsletter 22nd December", Date.new(2026, 12, 22))).to eq("2026-12-22")
  end

  it "keeps this year for a heading date up to a month after the scan" do
    expect(parse("Newsletter 8th December, Term 4 Week 9", Date.new(2026, 12, 7))).to eq("2026-12-08")
    expect(parse("Newsletter 2nd January", Date.new(2026, 12, 29))).to eq("2027-01-02")
    expect(parse("Term 4 News - Presentation Day 11 December", Date.new(2026, 11, 16))).to eq("2026-12-11")
    expect(parse("Newsletter 8th December", Date.new(2026, 11, 7))).to eq("2026-12-08")
    expect(parse("Newsletter 8th December", Date.new(2026, 11, 6))).to eq("2025-12-08")
  end

  it "walks back over non-leap years for a yearless 29 February" do
    expect(parse("Newsletter 29th February", Date.new(2026, 3, 1))).to eq("2024-02-29")
    expect(parse("Newsletter 29th February 2026")).to be_nil
  end

  it "rejects month-first, numeric, impossible, and dateless headings" do
    expect(parse("Newsletter November 24th, Term 4 Week 7")).to be_nil
    expect(parse("Newsletter 24/11/2026")).to be_nil
    expect(parse("Newsletter 31st February 2026")).to be_nil
    expect(parse("Newsletter 31st February")).to be_nil
    expect(parse("Term 4 Week 7 eNewsletter")).to be_nil
    expect(parse(nil)).to be_nil
    expect(parse("")).to be_nil
    expect(described_class.parse("Newsletter 24th November", reference_date: nil)).to be_nil
  end

  it "keeps the algorithm helpers private" do
    expect(described_class).to respond_to(:parse)
    expect(described_class).not_to respond_to(:safe_date)
    expect(described_class).not_to respond_to(:date_for_match)
    expect(described_class).not_to respond_to(:yearless_date)
  end

  it "does not read a week, term or issue number as the day of the month" do
    ["Term 4 Week 10 December 2026", "Term 4 Wk 9 December 2026", "Term 1 March 2026", "Issue 12 November 2026",
     "Edition 12 November 2026", "Volume 7 May 2026", "Wk. 9 December 2026", "Vol. 7 May 2026",
     "Issue No. 12 November 2026", "Issue #12 November 2026"].each { |heading| expect(parse(heading)).to be_nil }
    expect(parse("Term 4 Week 9 8 December 2026")).to eq("2026-12-08")
    expect(parse("Term 4 Week 10 December, updated 11 December 2026")).to eq("2026-12-11")
  end

  it "still reads a day that can't be a count, whatever word comes before it" do
    expect(parse("Newsletter Issue 24th November 2026")).to eq("2026-11-24")
    expect(parse("Newsletter Edition 1 st December 2026")).to eq("2026-12-01")
    expect(parse("End of Term 18 December 2026")).to eq("2026-12-18")
    expect(parse("Grand Piano 5 March 2026")).to eq("2026-03-05")
  end

  it "uses a year printed later in the heading" do
    friday = Date.new(2026, 11, 27)
    expect(parse("Week 8: 30 November - 4 December 2026", friday)).to eq("2026-11-30")
    expect(parse("Newsletter 8th December, Term 4 Week 9, 2025", Date.new(2026, 12, 9))).to eq("2025-12-08")
    expect(parse("Holiday news 30 December - 3 January 2027", Date.new(2026, 12, 18))).to eq("2026-12-30")
  end

  it "ignores a later year that can't be this newsletter's" do
    scanned = Date.new(2026, 11, 25)
    expect(parse("Newsletter 24th November - Enrolments for 2027 open", scanned)).to eq("2026-11-24")
    expect(parse("Newsletter 24th November - Serving families since 2001", scanned)).to eq("2026-11-24")
  end

  it "ignores a later year that belongs to something else in the heading" do
    ["2025 Annual Report", "Annual Report 2025", "School Plan 2024-2027", "Example School NSW 2021"].each do |rest|
      expect(parse("Newsletter 10th February, Term 1 Week 3 - #{rest}", Date.new(2026, 2, 12))).to eq("2026-02-10")
    end
    expect(parse("Newsletter 24th November, Term 4 Week 7, 2026 (next issue 2 February)", Date.new(2026, 11, 25)))
      .to eq("2026-11-24")
  end

  it "uses the first date in the heading when several appear" do
    expect(parse("Assembly 1st January — Newsletter 24th November")).to eq("2027-01-01")
  end

  it "skips an impossible first token and uses the next valid date" do
    expect(parse("Newsletter 31st February — updated 24th November")).to eq("2026-11-24")
    expect(parse("Newsletter 31st February 2026 — updated 24th November 2026")).to eq("2026-11-24")
    expect(parse("Newsletter 31st February — still the only date-ish token")).to be_nil
  end
end
