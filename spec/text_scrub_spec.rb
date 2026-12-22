# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/text_scrub"

RSpec.describe SchoolBell::TextScrub do
  describe ".scrub_string" do
    it "returns valid strings unchanged and stringifies non-String values" do
      expect(described_class.scrub_string("Clean Photo")).to eq("Clean Photo")
      expect(described_class.scrub_string(nil)).to eq("")
      expect(described_class.scrub_string(123)).to eq("123")
      expect(described_class.scrub_string(:Year3)).to eq("Year3")
    end

    it "scrubs invalid UTF-8 bytes without raising" do
      bad = "Bad\xFF".dup.force_encoding(Encoding::UTF_8)

      result = described_class.scrub_string(bad)
      expect(result).to eq("Bad")
      expect(result.valid_encoding?).to be(true)
    end

    it "re-encodes BINARY-labelled strings to UTF-8 before scrubbing" do
      expect(described_class.scrub_string("Clean Photo".b)).to eq("Clean Photo")
      expect(described_class.scrub_string("Clean Photo".b).encoding).to eq(Encoding::UTF_8)

      result = described_class.scrub_string("Team\xFFPhoto".b)
      expect(result).to eq("TeamPhoto")
      expect(result.valid_encoding?).to be(true)
    end
  end

  describe ".strip_html_tags" do
    it "strips simple and script markup" do
      expect(described_class.strip_html_tags("<b>Hi</b>")).to eq("Hi")
      expect(described_class.strip_html_tags("<script>alert(1)</script><b>Sports</b> Day"))
        .to eq("alert(1)Sports Day")
    end

    it "scrubs binary-encoded markup before stripping tags" do
      expect(described_class.strip_html_tags("<b>Hi</b>".b)).to eq("Hi")
    end

    it "repeatedly strips nested HTML tags" do
      expect(described_class.strip_html_tags("<scr<script>ipt>Sports Day")).to eq("iptSports Day")
    end

    it "scrubs invalid UTF-8 and handles nil" do
      bad = "Bad\xFF".dup.force_encoding(Encoding::UTF_8)
      expect(described_class.strip_html_tags("<b>#{bad}</b>")).to eq("Bad")
      expect(described_class.strip_html_tags(nil)).to eq("")
    end
  end

  describe "regex constants" do
    it "matches HTML tags with HTML_TAG_REGEX" do
      expect(described_class::HTML_TAG_REGEX.match?("<b>Hi</b>")).to be(true)
      expect("<b>Hi</b>".gsub(described_class::HTML_TAG_REGEX, "")).to eq("Hi")
      expect(described_class::HTML_TAG_REGEX.match?("plain text")).to be(false)
    end

    it "matches ASCII control and Unicode bidi override characters with CONTROL_AND_BIDI_REGEX" do
      dirty = "Sports\u0000\u0007\u202A Day\u202E\u2066\u2069!"
      expect(dirty.gsub(described_class::CONTROL_AND_BIDI_REGEX, "")).to eq("Sports Day!")
      expect("Hall\u001F\u202B A".gsub(described_class::CONTROL_AND_BIDI_REGEX, "")).to eq("Hall A")
      expect(described_class::CONTROL_AND_BIDI_REGEX.match?("plain text")).to be(false)
    end
  end

  describe "Sanitizer constant identity" do
    it "shares the regex objects with Sanitizer" do
      require_relative "../lib/extraction/sanitizer"

      expect(SchoolBell::Extraction::Sanitizer::HTML_TAG_REGEX)
        .to equal(described_class::HTML_TAG_REGEX)
      expect(SchoolBell::Extraction::Sanitizer::CONTROL_AND_BIDI_REGEX)
        .to equal(described_class::CONTROL_AND_BIDI_REGEX)
    end
  end
end
