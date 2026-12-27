# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/public_holidays"
require_relative "../lib/term_calendar"

RSpec.describe SchoolBell::PublicHolidays do
  def on(iso) = described_class.name_on(Date.iso8601(iso))

  it "names each NSW holiday on the weekday it closes schools", :aggregate_failures do
    names = {
      "2026-04-03" => "Good Friday", "2027-03-29" => "Easter Monday", "2027-01-26" => "Australia Day",
      "2026-04-27" => "Anzac Day holiday", "2027-04-26" => "Anzac Day holiday", "2028-04-25" => "Anzac Day",
      "2027-06-14" => "King's Birthday", "2027-10-04" => "Labour Day", "2027-12-27" => "Christmas Day holiday",
      "2027-12-28" => "Boxing Day holiday", "2028-01-03" => "New Year's Day holiday",
      # The first Monday in August is a holiday for banks, not schools.
      "2027-08-02" => nil, "2027-06-15" => nil, "2099-01-01" => nil
    }
    expect(names.to_h { |iso, _name| [iso, on(iso)] }).to eq(names)
  end

  it "covers the same years as the term dates, on weekdays only", :aggregate_failures do
    dates = described_class.all.keys

    expect(dates.map(&:year).uniq).to eq(SchoolBell::TermCalendar::NSW_TERMS.keys)
    expect(dates.reject { |date| date.wday.between?(1, 5) }).to eq([])
    expect(dates).to eq(dates.sort)
    expect(dates.group_by(&:year).transform_values(&:size).values).to all(be_between(8, 10))
  end

  it "falls on nine school days from 2027 to 2030" do
    school_days = described_class.all.keys.select do |date|
      date.year.between?(2027, 2030) && SchoolBell::TermCalendar.school_day?(date)
    end

    expect(school_days.map(&:iso8601)).to eq(
      %w[2027-03-26 2027-03-29 2027-06-14 2028-04-25 2028-06-12 2029-03-30 2029-04-02 2029-06-11 2030-06-10]
    )
  end
end
