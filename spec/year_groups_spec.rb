# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/year_groups"

RSpec.describe SchoolBell::YearGroups do
  it "owns canonical year groups, whole-school labels, and kindergarten aliases in order" do
    expect(described_class::PRIMARY_YEAR_GROUPS).to eq(
      ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6"]
    )
    expect(described_class::WHOLE_SCHOOL_LABELS).to eq(["k-6", "k–6", "all", "whole school", "all years"])
    expect(described_class::KINDERGARTEN_ALIASES).to eq(%w[k kindy kindergarten])
  end

  it "normalizes, collects, formats attrs, and filters year groups" do
    expect(described_class.normalize_year_group(" Kindy ")).to eq("Kindergarten")
    expect(described_class.whole_school_label?(" K-6 ")).to be(true)
    notices = [
      { year_groups: ["Year 8", "Year 4", "Kindy", "K-6", "Year 7"] },
      { year_groups: [] },
      { year_groups: ["Year 3"] }
    ]
    expect(described_class.collect_year_groups(notices)).to eq(
      ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6", "Year 7", "Year 8"]
    )
    expect(described_class.notice_year_group_attr(year_groups: [])).to eq("all")
    expect(described_class.notice_year_group_attr(year_groups: ["K-6"])).to eq("all")
    expect(described_class.notice_year_group_attr(year_groups: ["Year 3", "Year 4"])).to eq("Year 3|Year 4")
    expect(described_class.matches_selected_year_groups?([], ["year 3"])).to be(true)
    expect(described_class.matches_selected_year_groups?(["Whole School"], ["year 3"])).to be(true)
    expect(described_class.matches_selected_year_groups?(["Year 3"], ["Year 3"])).to be(true)
    expect(described_class.matches_selected_year_groups?(["Year 4"], ["year 3"])).to be(false)
  end

  it "resolves matching children for a notice year groups list" do
    children = [
      { name: "Mia", year_group: "Year 3" },
      { name: "Jack", year_group: "Year 5" },
      { name: "Sam", year_group: "Kindergarten" }
    ]

    expect(described_class.matching_children(children, ["Year 3"])).to eq([children[0]])
    expect(described_class.matching_children(children, ["Kindy"])).to eq([children[2]])
    expect(described_class.matching_children(children, ["Year 4"])).to eq([])
    expect(described_class.matching_children(children, [])).to eq(children)
    expect(described_class.matching_children(children, ["K-6"])).to eq(children)
    expect(described_class.matching_children(children, ["Whole School"])).to eq(children)
    expect(described_class.matching_children(children, nil)).to eq(children)
    expect(described_class.matching_children(nil, ["Year 3"])).to eq([])
    expect(described_class.matching_children([], ["Year 3"])).to eq([])
  end

  it "canonicalizes case and whitespace variants of primary year groups" do
    expect(described_class.normalize_year_group("year 3")).to eq("Year 3")
    expect(described_class.normalize_year_group(" YEAR  4 ")).to eq("Year 4")
    expect(described_class.normalize_year_group("Year 7")).to eq("Year 7")
    expect(described_class.normalize_year_group("Small  Group")).to eq("Small Group")
  end

  it "matches children for case- and whitespace-variant notice labels" do
    children = [{ name: "Mia", year_group: "Year 3" }, { name: "Sam", year_group: "Kindergarten" }]

    expect(described_class.matching_children(children, ["year 3"])).to eq([{ name: "Mia", year_group: "Year 3" }])
    expect(described_class.matching_children(children, ["YEAR 3"])).to eq([{ name: "Mia", year_group: "Year 3" }])
    expect(described_class.matching_children(children, ["Year  3"])).to eq([{ name: "Mia", year_group: "Year 3" }])
    expect(described_class.matching_children(children, ["kindy"])).to eq([{ name: "Sam", year_group: "Kindergarten" }])
  end

  it "does not duplicate primary chips for case-variant labels and matches whitespace variants in filters" do
    expect(described_class.collect_year_groups([{ year_groups: ["year 3"] }]))
      .to eq(described_class::PRIMARY_YEAR_GROUPS)
    expect(described_class.matches_selected_year_groups?(["Year  3"], ["Year 3"])).to be(true)
    expect(described_class.notice_year_group_attr(year_groups: ["year 3", "YEAR 4"])).to eq("Year 3|Year 4")
  end

  it "canonicalizes whole-school synonym labels to K-6 (#26)" do
    ["All students", "K - 6", "K to 6", "Kindergarten to Year 6", "Whole-School"].each do |label|
      expect(described_class.normalize_year_group(label)).to eq("K-6")
      expect(described_class.whole_school_label?(label)).to be(true)
      expect(described_class.notice_year_group_attr(year_groups: [label])).to eq("all")
    end
  end

  it "matches every child for a whole-school synonym label (#26)" do
    children = [
      { name: "Mia", year_group: "Year 3" },
      { name: "Jack", year_group: "Year 5" },
      { name: "Sam", year_group: "Kindergarten" }
    ]

    expect(described_class.matching_children(children, ["All students"])).to eq(children)
    expect(described_class.matching_children(children, ["K - 6"])).to eq(children)
    expect(described_class.matching_children(children, ["Kindergarten to Year 6"])).to eq(children)
  end

  it "canonicalizes Yr and glued Year variants (#26)" do
    expect(described_class.normalize_year_group("Yr 3")).to eq("Year 3")
    expect(described_class.normalize_year_group("Yr.3")).to eq("Year 3")
    expect(described_class.normalize_year_group("Yr. 4")).to eq("Year 4")
    expect(described_class.normalize_year_group("Year3")).to eq("Year 3")
    expect(described_class.normalize_year_group("year5")).to eq("Year 5")

    children = [{ name: "Mia", year_group: "Year 3" }, { name: "Jack", year_group: "Year 5" }]
    expect(described_class.matching_children(children, ["Yr 3"])).to eq([{ name: "Mia", year_group: "Year 3" }])
    expect(described_class.matching_children(children, ["Year5"])).to eq([{ name: "Jack", year_group: "Year 5" }])
  end

  it "leaves non-canonical negative labels specific (#26)" do
    ["All Year 3 students", "Years 3-6", "K-2", "Whole school assembly"].each do |label|
      expect(described_class.normalize_year_group(label)).to eq(label)
      expect(described_class.whole_school_label?(label)).to be(false)
      expect(described_class.notice_year_group_attr(year_groups: [label])).to eq(label)
    end

    children = [{ name: "Mia", year_group: "Year 3" }]
    expect(described_class.matching_children(children, ["Years 3-6"])).to eq([])
    expect(described_class.matching_children(children, ["All Year 3 students"])).to eq([])
  end

  it "accepts string-keyed children and preserves settings order" do
    children = [
      { "name" => "Jack", "year_group" => "Year 5" },
      { "name" => "Mia", "year_group" => "Year 3" }
    ]

    expect(described_class.matching_children(children, ["Year 3", "Year 5"])).to eq(
      [{ name: "Jack", year_group: "Year 5" }, { name: "Mia", year_group: "Year 3" }]
    )
  end

  it "tolerates non-Hash records and malformed children when collecting and filtering" do
    expect(described_class.collect_year_groups([nil, "junk", 42, { year_groups: ["Year 3"] }]))
      .to eq(described_class::PRIMARY_YEAR_GROUPS)

    record = Object.new
    record.define_singleton_method(:[]) { |key| key == :year_groups ? ["Year 3"] : nil }
    expect(described_class.notice_year_group_attr(record)).to eq("Year 3")

    children = [
      "junk",
      nil,
      { name: "", year_group: "Year 3" },
      { name: "Mia", year_group: "" },
      { name: "  ", year_group: "Year 3" },
      { name: "Jack", year_group: "Year 5" }
    ]
    expect(described_class.matching_children(children, ["Year 5"]))
      .to eq([{ name: "Jack", year_group: "Year 5" }])
  end

  it "passes non-Hash values through symbolize_keys unchanged" do
    expect(described_class.symbolize_keys("junk")).to eq("junk")
    expect(described_class.symbolize_keys(nil)).to be_nil
    expect(described_class.symbolize_keys({ "year_groups" => ["Year 3"] })).to eq(year_groups: ["Year 3"])
  end
end
