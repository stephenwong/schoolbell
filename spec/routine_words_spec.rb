# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/routine_words"

RSpec.describe SchoolBell::RoutineWords do
  it "says how often a routine is on" do
    said = {
      {} => ["Weekly", "Every Tue"],
      { days_of_week: %w[FR mo] } => ["Weekly", "Every Mon, Fri"],
      { repeats: "fortnightly" } => ["Fortnightly", "Every second Tue"],
      { repeats: "fortnightly", days_of_week: %w[TU TH] } => ["Fortnightly", "Every second Tue, Thu"],
      { repeats: "monthly", month_week: 1 } => ["Monthly", "First Tue of the month"],
      { repeats: "monthly", month_week: -1 } => ["Monthly", "Last Tue of the month"],
      { repeats: "monthly" } => ["Monthly", "Monthly on Tue"],
      { repeats: "monthly", month_week: 2, days_of_week: %w[TU TH] } => ["Monthly", "Monthly on Tue, Thu"],
      { days_of_week: [] } => ["Weekly", nil]
    }
    seen = said.keys.to_h do |fields|
      routine = { days_of_week: ["TU"], **fields }
      [fields, [described_class.how_often(routine), described_class.schedule(routine)]]
    end

    expect(seen).to eq(said)
    tiles = [{}, { repeats: "fortnightly" }, { repeats: "monthly", month_week: 3 }, { repeats: "monthly" }]
    expect(tiles.map { |fields| described_class.tile(fields) }).to eq(["WEEKLY", "2 WKS", "3RD", "MONTH"])
    short = [{}, { repeats: "fortnightly" }, { days_of_week: [] }].map do |fields|
      described_class.short_schedule({ days_of_week: ["TU"], **fields })
    end
    expect(short).to eq(["Tue", "Every second Tue", nil])
    expect(described_class.schedule({ days_of_week: %w[MO WE] }) { |days| days.join(" and ") })
      .to eq("Every Mon and Wed")
  end
end
