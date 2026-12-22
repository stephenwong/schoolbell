# frozen_string_literal: true

require "spec_helper"
require "ingestion/html_extractor"
require_relative "../support/schoolzine_fixture"

RSpec.describe SchoolBell::Ingestion::HtmlExtractor do
  include SchoolzineFixture

  subject(:extractor) { described_class.new }

  let(:fixture_path) { schoolzine_fixture_path }
  let(:schoolzine_html) { read_schoolzine_fixture }

  describe "#extract!" do
    it "extracts clean text and metadata from a Schoolzine-style HTML newsletter" do
      result = extractor.extract!(schoolzine_html)

      expect(result[:sha256]).to match(/\A[0-9a-f]{64}\z/)
      expect(result[:byte_size]).to eq(schoolzine_html.bytesize)
      expect(result[:char_count]).to eq(result[:text].length)
      expect(result[:text]).to include("Newsletter 8th December, Term 4 Week 9")
      expect(result[:text]).to include("Principal's Message")
      expect(result[:text]).to include("Zone Athletics Carnival")
      expect(result[:text]).to include("Stage 2 Zoo Excursion")
      expect(result[:text]).to include("Departs 9:00am & returns 2:45pm")
      expect(result[:text]).not_to include("window.__szConfig")
      expect(result[:text]).not_to include(".articleHeader")
      expect(result[:text]).not_to include("JavaScript is disabled")
      expect(result[:text]).not_to include("Blueprint newsletter layout")
    end

    it "captures the fixture h1 verbatim as :heading" do
      expect(extractor.extract!(schoolzine_html)[:heading]).to eq("Newsletter 8th December, Term 4 Week 9")
    end

    it "strips inner markup and decodes entities in the captured heading" do
      html = "<html><body><h1>Newsletter <span>24th</span> &amp; Notices</h1><p>Body text</p></body></html>"
      expect(extractor.extract!(html)[:heading]).to eq("Newsletter 24th & Notices")
    end

    it "captures the first h1 when there are multiple h1 elements" do
      html = "<html><body><h1>First Heading</h1><h1>Second Heading</h1><p>Body text</p></body></html>"
      expect(extractor.extract!(html)[:heading]).to eq("First Heading")
    end

    it "captures the heading when a quoted attribute value contains >" do
      quoted = %(<html><body><h1 title="a>b">Real Heading</h1><p>Body text</p></body></html>)
      expect(extractor.extract!(quoted)[:heading]).to eq("Real Heading")
    end

    it "returns a nil heading when there is no h1, only a lower heading" do
      no_h1 = "<html><body><h2>Newsletter 8th December</h2><p>Body text</p></body></html>"
      expect(extractor.extract!(no_h1)[:heading]).to be_nil
    end

    it "returns a nil heading when there is only a title element" do
      titled = "<html><head><title>Newsletter 8th December</title></head><body><p>Body text</p></body></html>"
      expect(extractor.extract!(titled)[:heading]).to be_nil
    end

    it "returns a nil heading when the h1 is empty" do
      empty_h1 = "<html><body><h1>   </h1><p>Body text</p></body></html>"
      expect(extractor.extract!(empty_h1)[:heading]).to be_nil
    end

    it "caps the captured heading at MAX_TITLE_LENGTH" do
      long_heading = "N" * 250
      html = "<html><body><h1>#{long_heading}</h1><p>Body text</p></body></html>"
      expect(extractor.extract!(html)[:heading].length).to eq(SchoolBell::ValidationConstants::MAX_TITLE_LENGTH)
    end

    it "scrubs control and bidi characters from the captured heading" do
      dirty = "<html><body><h1>News\u202E\u200E\u200F\uFEFFletter\u0007&nbsp;One</h1><p>Body text</p></body></html>"
      expect(extractor.extract!(dirty)[:heading]).to eq("Newsletter One")
    end

    it "pins the fixture sha256 as a canary for tag-stripping and entity decoding" do
      expect(extractor.extract!(schoolzine_html)[:sha256])
        .to eq("a3c4c328f4b0cf3ac927a3bd5b3a97f85a5cb1a58d6f6fc6322cb93b0fc53027")
    end

    it "produces the same sha256 when only dynamic script/meta tokens change" do
      first = extractor.extract!(schoolzine_html)
      mutated = schoolzine_html.sub("dynamic-token-abc123", "dynamic-token-xyz999")
      second = extractor.extract!(mutated)

      expect(second[:sha256]).to eq(first[:sha256])
    end

    it "preserves block boundaries as newlines so adjacent elements do not merge" do
      html = "<html><body><h2>Sport</h2><p>Carnival Friday</p><ul><li>Item 1</li><li>Item 2</li></ul></body></html>"
      result = extractor.extract!(html)

      expect(result[:text]).to eq("Sport\nCarnival Friday\nItem 1\nItem 2")
    end

    it "truncates extracted text to MAX_TEXT_CHARS" do
      long_body = "a" * (described_class::MAX_TEXT_CHARS + 500)
      html = "<html><body><p>#{long_body}</p></body></html>"
      result = extractor.extract!(html)

      expect(result[:char_count]).to eq(described_class::MAX_TEXT_CHARS)
      expect(result[:text].length).to eq(described_class::MAX_TEXT_CHARS)
    end

    it "rejects nil or empty input" do
      expect { extractor.extract!(nil) }.to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /empty/i)
      expect { extractor.extract!("") }.to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /empty/i)
    end

    it "rejects input exceeding MAX_BYTES" do
      oversized = "<html><body>#{"x" * described_class::MAX_BYTES}</body></html>"
      expect { extractor.extract!(oversized) }
        .to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /byte limit/i)
    end

    it "rejects non-HTML content such as PDFs or plain JSON" do
      expect { extractor.extract!("%PDF-1.4\n%%EOF") }
        .to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /valid HTML/i)
      expect { extractor.extract!('{"events": []}') }
        .to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /valid HTML/i)
    end

    it "rejects HTML that yields no readable text after stripping scripts and styles" do
      empty_shell = "<html><head><style>body{}</style></head><body><script>alert(1)</script></body></html>"
      expect { extractor.extract!(empty_shell) }
        .to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /no readable text/i)
    end

    it "extracts same-origin flyer image URLs while skipping galleries, footers, tiny icons, and external hosts" do
      result = extractor.extract!(schoolzine_html, source_url: "https://school.example.edu.au/enews?nid=1")

      expect(result[:image_urls]).to include("https://school.example.edu.au/_rimage/media/2/800x0/webp/term4-dates-flyer.webp")
      expect(result[:image_urls]).not_to include(match(/gallery-photo/))
      expect(result[:image_urls]).not_to include(match(/sponsor-logo/))
    end

    it "scrubs invalid UTF-8 bytes from binary HTML payloads instead of raising ArgumentError" do
      raw_html = "<html><body><p>Parent\x92s Night &amp; Caf\xE9</p></body></html>".b
      result = extractor.extract!(raw_html)

      expect(result[:text]).to eq("Parents Night & Caf")
    end

    it "scrubs UTF-16LE-tagged payloads by byte-reinterpretation instead of preserving their encoding" do
      raw_html = "<html><body><p>Hello</p></body></html>".dup.force_encoding(Encoding::UTF_16LE)
      result = extractor.extract!(raw_html)

      expect(result[:text]).to eq("Hello")
    end

    it "rescues Regexp::TimeoutError as HtmlExtractionError" do
      allow(extractor).to receive(:strip_comments_and_noise).and_raise(Regexp::TimeoutError, "timeout")

      expect { extractor.extract!("<html><body><p>Hello</p></body></html>") }
        .to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /timed out/i)
    end

    it "does not leak attribute tails when a quoted attribute value contains >" do
      html = %(<html><body><p title="2 > 1">Carnival Friday</p></body></html>)
      expect(extractor.extract!(html)[:text]).to eq("Carnival Friday")
    end

    it "keeps nested heading markup with quoted > intact" do
      html = %(<html><body><h1>Newsletter <span title="a>b">24th</span> November</h1><p>Body text</p></body></html>)
      expect(extractor.extract!(html)[:heading]).to eq("Newsletter 24th November")
    end

    it "preserves prose around a stray < that does not start a tag" do
      html = "<html><body><p>Under 50 < 100 spots are left</p></body></html>"
      expect(extractor.extract!(html)[:text]).to eq("Under 50 < 100 spots are left")
    end

    it "decodes curated named entities in body and heading but keeps double-encoded literals" do
      html = "<html><body><h1>News &ndash; 24th &amp; Notices</h1>" \
             "<p>Parents&rsquo; night &copy; 2026 &bull; wait&hellip;</p>" \
             "<p>&ldquo;Go&rdquo; &mdash; done &amp;ndash;</p></body></html>"
      result = extractor.extract!(html)
      expect(result[:heading]).to eq("News – 24th & Notices")
      expect(result[:text]).to include("Parents’ night © 2026 • wait…")
      expect(result[:text]).to include("“Go” — done &ndash;")
    end

    it "completes quickly with thousands of unclosed script tags and keeps readable text" do
      html = "<html><body>#{"<script>" * 20_000}<p>Readable paragraph</p></body></html>"
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = extractor.extract!(html)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      expect(result[:text]).to include("Readable paragraph")
      expect(elapsed).to be < 1.0
    end

    it "degrades to no candidate images on Regexp timeout in the image path but returns text" do
      original_timeout = Regexp.respond_to?(:timeout) ? Regexp.timeout : nil
      Regexp.timeout = 0.2 if Regexp.respond_to?(:timeout=)
      html = "<html><body>#{"<header>" * 20_000}<p>Readable paragraph</p>" \
             '<img src="/flyers/term4.webp" width="800" height="600"></body></html>'
      result = extractor.extract!(html, source_url: "https://school.example.edu.au/enews?nid=1")
      expect(result[:text]).to include("Readable paragraph")
      expect(result[:image_urls]).to eq([])
    ensure
      Regexp.timeout = original_timeout if Regexp.respond_to?(:timeout=)
    end
  end
end
