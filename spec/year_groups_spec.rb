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
end
