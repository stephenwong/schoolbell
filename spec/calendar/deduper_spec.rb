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

  describe ".normalize_title" do
    it "lowercases, normalizes Unicode dashes/quotes/punctuation to spaces, and collapses whitespace" do
      expect(described_class.normalize_title("  End–of—Year  Mass: 'Whole School'! "))
        .to eq("end year mass whole school")
      expect(described_class.normalize_title("Year 3’s \"Book-Week\" Parade"))
        .to eq("year 3 s book week parade")
    end

    it "treats & and and identically and drops common stop words" do
      expect(described_class.normalize_title("Band & Choir")).to eq("band choir")
      expect(described_class.normalize_title("Band and Choir")).to eq("band choir")
      expect(described_class.normalize_title("Mass for Year 6")).to eq("mass year 6")
      expect(described_class.normalize_title("Mass at the School Hall")).to eq("mass school hall")
    end

    it "handles nil and blank titles" do
      expect(described_class.normalize_title(nil)).to eq("")
      expect(described_class.normalize_title("   ")).to eq("")
    end
  end

  describe ".routine_fingerprint" do
    it "computes the canonical SHA-256 digest for routines" do
      routine = { "title" => "Sports Uniform Day", "days_of_week" => %w[TU MO],
                  "year_groups" => ["Year 4", "Year 3"] }
      expected = Digest::SHA256.hexdigest("routine:sports uniform day:Year 3,Year 4:MO,TU")

      expect(described_class.routine_fingerprint(routine)).to eq(expected)
      expect(described_class.routine_fingerprint(nil)).to eq(
        Digest::SHA256.hexdigest("routine:::")
      )
    end
  end

  describe ".canonical_key" do
    it "returns [normalized_title, start_date] ignoring volatile fields" do
      a = { title: "End of Year Mass – Whole School", start_date: "2026-12-10", location: "Church" }
      b = { "title" => "end of year mass: whole school", "start_date" => "2026-12-10",
            "location" => "School Hall", "start_time" => "09:30", "year_groups" => ["Year 6"] }

      expect(described_class.canonical_key(a)).to eq(["end year mass whole school", "2026-12-10"])
      expect(described_class.canonical_key(b)).to eq(described_class.canonical_key(a))
    end

    it "equates & vs and and stop-word-only differences on the same date" do
      a = { title: "Band & Choir Night", start_date: "2026-12-10" }
      b = { title: "Band and Choir Night", start_date: "2026-12-10" }
      c = { title: "Mass for Year 6", start_date: "2026-12-10" }
      d = { title: "Mass Year 6", start_date: "2026-12-10" }

      expect(described_class.canonical_key(a)).to eq(described_class.canonical_key(b))
      expect(described_class.canonical_key(c)).to eq(described_class.canonical_key(d))
    end
  end
end
