# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/validation_constants"

RSpec.describe SchoolBell::ValidationConstants do
  it "defines canonical validation limits, regexes, weekdays, and defaults" do
    expect(described_class::ISO_DATE_REGEX).to eq(/\A\d{4}-\d{2}-\d{2}\z/)
    expect(described_class::TIME_REGEX).to eq(/\A(?:[01]\d|2[0-3]):[0-5]\d\z/)
    expect(described_class::WEEKDAYS).to eq(%w[MO TU WE TH FR])
    expect(described_class::WEEKDAY_TO_WDAY).to eq(
      { "MO" => 1, "TU" => 2, "WE" => 3, "TH" => 4, "FR" => 5 }
    )
    expect(described_class::WDAY_TO_WEEKDAY).to eq(
      { 1 => "MO", 2 => "TU", 3 => "WE", 4 => "TH", 5 => "FR" }
    )
    expect(described_class::MAX_TITLE_LENGTH).to eq(200)
    expect(described_class::MAX_LOCATION_LENGTH).to eq(200)
    expect(described_class::MAX_YEAR_GROUPS).to eq(20)
    expect(described_class::MAX_YEAR_GROUP_LENGTH).to eq(50)
    expect(described_class::DEFAULT_REMINDER_TIME).to eq("07:00")
    expect(described_class::MAX_EXTRACTED_EFFECTIVE_LABEL_LENGTH).to eq(100)
    expect(described_class::MAX_MANUAL_EFFECTIVE_LABEL_LENGTH).to eq(80)
  end
end
