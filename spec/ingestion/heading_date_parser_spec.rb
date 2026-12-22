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

  it "uses the first date in the heading when several appear" do
    expect(parse("Assembly 1st January — Newsletter 24th November")).to eq("2026-01-01")
  end

  it "skips an impossible first token and uses the next valid date" do
    expect(parse("Newsletter 31st February — updated 24th November")).to eq("2026-11-24")
    expect(parse("Newsletter 31st February 2026 — updated 24th November 2026")).to eq("2026-11-24")
    expect(parse("Newsletter 31st February — still the only date-ish token")).to be_nil
  end
end
