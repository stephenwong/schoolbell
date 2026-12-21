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
