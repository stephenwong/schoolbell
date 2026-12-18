# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../../lib/calendar/deduper"

RSpec.describe SchoolBell::Calendar::Deduper do
  describe ".fingerprint" do
    let(:base_event) do
      {
        title: "Athletics Carnival",
        start_date: "2026-09-18",
        start_time: "09:00",
        location: "School Oval",
        year_groups: ["Year 3", "Year 4"]
      }
    end

    it "computes the canonical SHA-256 hex digest" do
      expected = Digest::SHA256.hexdigest("athletics carnival|2026-09-18|09:00|school oval|year 3,year 4")
      expect(described_class.fingerprint(base_event)).to eq(expected)
    end

    it "normalizes case and surrounding whitespace" do
      messy_event = {
        title: "  ATHLETICS Carnival ",
        start_date: " 2026-09-18 ",
        start_time: " 09:00 ",
        location: "  SCHOOL OVAL ",
        year_groups: ["  YEAR 4 ", "year 3"]
      }

      expect(described_class.fingerprint(messy_event)).to eq(described_class.fingerprint(base_event))
    end

    it "handles string-keyed hashes identically to symbol-keyed hashes" do
      string_keyed = {
        "title" => "Athletics Carnival",
        "start_date" => "2026-09-18",
        "start_time" => "09:00",
        "location" => "School Oval",
        "year_groups" => ["Year 4", "Year 3"]
      }

      expect(described_class.fingerprint(string_keyed)).to eq(described_class.fingerprint(base_event))
    end

    it "handles nil optional fields safely" do
      minimal = { title: "Pupil Free Day", start_date: "2026-10-12" }
      expected = Digest::SHA256.hexdigest("pupil free day|2026-10-12|||")

      expect(described_class.fingerprint(minimal)).to eq(expected)
    end

    it "produces different fingerprints when any canonical field changes" do
      other = base_event.merge(location: "Main Hall")
      expect(described_class.fingerprint(other)).not_to eq(described_class.fingerprint(base_event))
    end
  end
end
