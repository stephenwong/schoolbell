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
end
