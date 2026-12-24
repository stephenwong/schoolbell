# frozen_string_literal: true

require "spec_helper"
require "store/retention"

RSpec.describe SchoolBell::Store::Retention do
  let(:now) { Time.utc(2026, 12, 24) }

  it "keeps an item for 180 days after its date, and at least 30 days from now" do
    expect(described_class.compute_expires_at("2027-01-01", now)).to eq(Time.utc(2027, 6, 30))
    expect(described_class.compute_expires_at("2020-01-01", now)).to eq(Time.utc(2027, 1, 23))
  end

  it "keeps an undated or unreadable item for 180 days, unless it's in a calendar" do
    rows = {
      "no date" => [nil, false], "unreadable date" => ["not-a-date", false],
      "no date, in a calendar" => ["", true], "unreadable date, in a calendar" => ["not-a-date", true],
      "dated, in a calendar" => ["2027-01-01", true]
    }
    results = rows.transform_values do |date, linked|
      described_class.compute_expires_at(date, now, calendar_linked: linked)
    end

    expect(results).to eq(
      "no date" => Time.utc(2027, 6, 22), "unreadable date" => Time.utc(2027, 6, 22),
      "no date, in a calendar" => nil, "unreadable date, in a calendar" => nil,
      "dated, in a calendar" => Time.utc(2027, 6, 30)
    )
  end

  # Firestore refuses a time after the year 9999, which stopped the whole save.
  it "keeps the expiry of a placeholder date in a year that Firestore accepts" do
    expect(described_class.compute_expires_at("9999-12-31", now).year).to eq(9999)
  end
end
