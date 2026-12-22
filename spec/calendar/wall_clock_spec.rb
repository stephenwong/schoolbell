# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/calendar/wall_clock"

RSpec.describe SchoolBell::Calendar::WallClock do
  describe ".parse_hour_minute" do
    it "parses valid hour:minute values including a single-digit hour (#86)" do
      expect(described_class.parse_hour_minute("7:00")).to eq([7, 0])
      expect(described_class.parse_hour_minute("07:05")).to eq([7, 5])
      expect(described_class.parse_hour_minute("23:59")).to eq([23, 59])
      expect(described_class.parse_hour_minute("0:00")).to eq([0, 0])
    end

    it "raises InvalidEventError for out-of-range or garbage values (#86)" do
      ["25:99", "24:00", "12:60", "abc", "12", "12:34:56", "", nil].each do |bad|
        expect { described_class.parse_hour_minute(bad) }
          .to raise_error(SchoolBell::Calendar::InvalidEventError)
      end
    end
  end

  describe ".format" do
    it "formats the wall-clock time on the given date" do
      expect(described_class.format(Date.new(2026, 9, 22), 7, 5)).to eq("2026-09-22T07:05:00")
    end

    it "rolls over midnight when the offset crosses into the next day" do
      expect(described_class.format(Date.new(2026, 9, 22), 23, 30, offset_seconds: 3600))
        .to eq("2026-09-23T00:30:00")
    end

    it "rolls back to the previous day when a negative offset crosses midnight" do
      expect(described_class.format(Date.new(2026, 9, 22), 0, 30, offset_seconds: -3600))
        .to eq("2026-09-21T23:30:00")
    end
  end

  # parse_iso_date! is lenient-but-raising by contract (#222): ISO dates and
  # legacy formats like "Oct 12 2026" both parse; garbage raises.
  describe ".parse_iso_date!" do
    it "parses ISO and lenient legacy date formats" do
      {
        "2026-10-12" => Date.new(2026, 10, 12),
        "Oct 12 2026" => Date.new(2026, 10, 12),
        "12 Oct 2026" => Date.new(2026, 10, 12)
      }.each do |input, expected|
        expect(described_class.parse_iso_date!(input, error_message: "bad date: #{input}")).to eq(expected)
      end
    end

    it "raises InvalidEventError with the caller-supplied message for garbage input" do
      ["not-a-date", "", nil].each do |bad|
        expect { described_class.parse_iso_date!(bad, error_message: "bad date: #{bad}") }
          .to raise_error(SchoolBell::Calendar::InvalidEventError, "bad date: #{bad}")
      end
    end
  end
end
