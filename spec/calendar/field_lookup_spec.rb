# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/field_lookup"

RSpec.describe SchoolBell::Calendar::FieldLookup do
  it "reads exact symbol/string key precedence and nil data safely" do
    expect(described_class.field(nil, :title)).to be_nil
    expect(described_class.field({ title: "Symbol" }, :title)).to eq("Symbol")
    expect(described_class.field({ "title" => "String" }, :title)).to eq("String")
    expect(described_class.field({ title: nil, "title" => "Fallback" }, :title)).to be_nil
    expect(described_class.field({ title: false, "title" => "Fallback" }, :title)).to be(false)
  end

  it "scrubs invalid UTF-8 at the field boundary without raising" do
    bad_title = "Bad\xFFTitle".dup.force_encoding("UTF-8")
    expect(described_class.field({ title: bad_title }, :title)).to eq("BadTitle")
    expect(described_class.field({ title: bad_title }, :title).valid_encoding?).to be(true)
    expect(described_class.non_empty_str({ title: "  #{bad_title}  " }, :title)).to eq("BadTitle")
    expect(described_class.field({ title: false }, :title)).to be(false)
    expect(described_class.field({ page_number: 3 }, :page_number)).to eq(3)
  end

  it "scrubs invalid UTF-8 nested in lists and hashes returned by field" do
    bad_year = "Year\xFF3".dup.force_encoding("UTF-8")
    expect(described_class.field({ year_groups: [bad_year] }, :year_groups)).to eq(["Year3"])
    bad_quote = "A\xFFB".dup.force_encoding("UTF-8")
    expect(described_class.field({ mentions: [{ quote: bad_quote }] }, :mentions)).to eq([{ quote: "AB" }])
  end

  it "scrubs invalid UTF-8 in clean_list items" do
    bad_year = " Year\xFF3 ".dup.force_encoding("UTF-8")
    expect(described_class.clean_list([bad_year, ""])).to eq(["Year3"])
  end

  it "re-encodes BINARY-labelled strings to UTF-8 before scrubbing" do
    binary_title = "Team\xFFPhoto".b
    expect(described_class.field({ title: binary_title }, :title)).to eq("TeamPhoto")
    expect(described_class.field({ title: binary_title }, :title).encoding).to eq(Encoding::UTF_8)
    expect(described_class.field({ title: "Clean Photo".b }, :title)).to eq("Clean Photo")
  end

  it "returns trimmed non-empty strings and clean lists" do
    expect(described_class.non_empty_str(nil, :title)).to be_nil
    expect(described_class.non_empty_str({ title: "  Hall  " }, :title)).to eq("Hall")
    expect(described_class.non_empty_str({ title: "   " }, :title)).to be_nil
    expect(described_class.non_empty_str({ title: false }, :title)).to eq("false")
    expect(described_class.clean_list(nil)).to eq([])
    expect(described_class.clean_list(" Year 3 ")).to eq(["Year 3"])
    expect(described_class.clean_list([" Year 1 ", "", "  ", "Year 2", "Year 1"])).to eq(["Year 1", "Year 2", "Year 1"])
  end
end
