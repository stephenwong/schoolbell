# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/validation_constants"

RSpec.describe SchoolBell::ValidationConstants do
  it "provides shared date/time normalization and clamping rules" do
    expect(described_class.normalize_iso_date("2026-09-20")).to eq("2026-09-20")
    expect(described_class.normalize_iso_date("2026-02-30")).to be_nil
    expect(described_class.normalize_iso_date("not-a-date")).to be_nil
    expect(described_class.normalize_time("09:30")).to eq("09:30")
    expect(described_class.normalize_time("24:00")).to be_nil
    # Nothing may ride along on either side of a date or time.
    expect(described_class.normalize_time("09:30pm<b>")).to be_nil
    expect(described_class.normalize_time("<b>09:30")).to be_nil
    expect(described_class.normalize_iso_date("2026-09-20<b>")).to be_nil
    expect(described_class.normalize_iso_date("<b>2026-09-20")).to be_nil
    expect(described_class.clamp_end_date("2026-09-20", "2026-09-18")).to be_nil
    expect(described_class.clamp_end_date("", "2026-09-18")).to eq("2026-09-18")
    expect(described_class.clamp_end_time("10:00", "09:30", same_day: true)).to be_nil
    expect(described_class.clamp_end_time("10:00", "09:30", same_day: false)).to eq("09:30")
    expect(described_class.clamp_end_time("19:00", "00:00", same_day: true)).to eq("00:00")
    expect(described_class.clamp_end_time("00:00", "00:00", same_day: true)).to be_nil
  end
end
