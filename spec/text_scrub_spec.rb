# frozen_string_literal: true

require "spec_helper"
require_relative "support/processor_time"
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

    it "keeps brackets that compare numbers, and the words between them" do
      ["under <5 free, adults >18 $5", "swims <25m", "Kids < 5 free", "I <3 Kindy", "Over >$20 only",
       "<=5 free, adults >= 18 $5", "<.5 km, then >1.5 km"].each do |text|
        expect(described_class.strip_html_tags(text)).to eq(text)
      end
    end

    it "only treats a bracket as a tag when a tag's name follows it" do
      expect(described_class.strip_html_tags("Ages < or > 5, a < b and c > d")).to eq("Ages  or > 5, a  b and c  d")
      expect(described_class.strip_html_tags("a</b>b<!-- c -->d<?xml e?>f<BR/>g")).to eq("abdfg")
      expect(described_class.strip_html_tags("< script>x< /script>")).to eq(" scriptx /script")
    end

    it "keeps an email address written in angle brackets" do
      expect(described_class.strip_html_tags("Jane Smith <jsmith@school.example> by Friday"))
        .to eq("Jane Smith jsmith@school.example by Friday")
    end

    it "never joins an email address in angle brackets to the words beside it" do
      {
        "Ask office@school.example<mailto:office@school.example> today" => "Ask office@school.example today",
        "Ask Zo\u00EB<zoe@school.example>or call" => "Ask Zo\u00EB zoe@school.example or call",
        "Ask Jane (<jane@school.example>)." => "Ask Jane (jane@school.example)."
      }.each { |text, expected| expect(described_class.strip_html_tags(text)).to eq(expected) }
    end

    it "never leaves anything a browser could read as the start of a tag" do
      ["<5<b>script>x", "<<a@b.example>script>x", "<img src=x onerror=alert(1)", "< <b>b>x", "<!--5--><b",
       "<5</b", "<=5<b>script>x", "<=<b>5", "<.<b>5", "#{"<" * 40}#{"b>" * 40}"].each do |text|
        expect(described_class.strip_html_tags(text)).not_to match(%r{<[a-z/!?]}i), text
      end
    end

    it "is quick, however many brackets are inside each other" do
      ["#{"<" * 25_000}#{"b>" * 25_000}", "<b" * 25_000].each do |text|
        expect(processor_seconds { described_class.strip_html_tags(text) }).to be < 1
      end
    end
  end

  describe ".strip_links" do
    it "removes links but keeps the ones the caller allows" do
      text = "See https://evil.test/x, www.evil.test, evil.test/y or data:text/html,hi"

      expect(described_class.strip_links(text).squeeze(" ")).to eq("See or ")
      expect(described_class.strip_links("a.test b.test") { |link| link == "b.test" }).to eq(" b.test")
    end

    it "keeps the words when a sentence starts straight after a full stop" do
      {
        "Pay by 5pm.No late payments" => "Pay by 5pm. No late payments",
        "Wattle Zoo.Cost is $25.Permission notes" => "Wattle Zoo. Cost is $25. Permission notes",
        "Assembly at 2pm.Parents/carers welcome" => "Assembly at 2pm. Parents/carers welcome",
        "Open Mon.Wed.Fri" => "Open Mon. Wed. Fri",
        "St.Elsewhere Hall" => "St. Elsewhere Hall",
        "K.Smith's class" => "K. Smith's class"
      }.each { |text, expected| expect(described_class.strip_links(text)).to eq(expected) }
    end

    it "never leaves a working link behind when it splits sentences" do
      expect(described_class.strip_links("Go to evil.test.Bring a hat")).to eq("Go to . Bring a hat")
      expect(described_class.strip_links("Go to Evil.Test")).to eq("Go to Evil. Test")
      expect(described_class.strip_links("Go to Evil.Test/Phish or www.Evil.Test")).to eq("Go to Evil. Test/Phish or ")
      expect(described_class.strip_links("2pm.Parents/evil.test/x")).to eq("2pm. Parents/")
      expect(described_class.strip_links("Go to https://a.Evil")).to eq("Go to ")
    end

    it "keeps whole email addresses, including ones with dots before the @" do
      %w[jane.citizen p.and.c Sam.O-Day+kindy].each do |name|
        text = "Email #{name}@school.example.edu.au today"

        expect(described_class.strip_links(text)).to eq(text)
      end
    end

    it "keeps email addresses whose domain has a hyphen, but not a link after one" do
      ["office@st-example.nsw.edu.au", "office@mail.st-example.edu.au", "a_b@x-y-z.example"].each do |address|
        expect(described_class.strip_links("Email #{address}, thanks.")).to eq("Email #{address}, thanks.")
        expect(described_class.strip_links("#{address} -evil.test/me")).to eq("#{address} -")
      end
    end

    it "does not mistake a link with an @ in it for an email address" do
      ["evil.test/@me", "www.evil.test@ now", "https://me@evil.test", "evil.test@/me"].each do |text|
        expect(described_class.strip_links(text)).not_to include("evil.test")
      end
    end

    it "takes linear time, whatever the AI sends back" do
      expect(Regexp.linear_time?(described_class::LINK_PATTERN)).to be(true)
      expect(Regexp.linear_time?(described_class::JOINED_SENTENCES)).to be(true)
    end

    it "only treats data: as a link when it is written like one" do
      expect(described_class.strip_links("Data: collection for NAPLAN")).to eq("Data: collection for NAPLAN")
      expect(described_class.strip_links("a data:text/html,x b data: image/png;base64,x c data:,x")).to eq("a  b  c ")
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

      expect(SchoolBell::Extraction::Sanitizer::CONTROL_AND_BIDI_REGEX)
        .to equal(described_class::CONTROL_AND_BIDI_REGEX)
    end
  end
end
