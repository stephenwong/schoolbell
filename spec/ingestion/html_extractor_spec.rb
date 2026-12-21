# frozen_string_literal: true

require "spec_helper"
require "ingestion/html_extractor"

RSpec.describe SchoolBell::Ingestion::HtmlExtractor do
  subject(:extractor) { described_class.new }

  let(:fixture_path) { File.expand_path("../fixtures/schoolzine_sample.html", __dir__) }
  let(:schoolzine_html) { File.read(fixture_path) }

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

    it "filters out small icons, external ad domains, and caps candidate images at MAX_IMAGES" do
      imgs = (1..10).map { |i| %(<img src="/_rimage/media/#{i}/flyer.webp" width="600" height="400">) }.join
      html = <<~HTML
        <html><body>
          <img src="/_rimage/media/icon.png" width="48" height="48">
          <img src="https://ads.thirdparty.test/banner.jpg" width="800" height="400">
          #{imgs}
          <p>Upcoming events</p>
        </body></html>
      HTML

      result = extractor.extract!(html, source_url: "https://school.example.edu.au/enews?nid=1")
      expect(result[:image_urls].size).to eq(described_class::MAX_IMAGES)
      expect(result[:image_urls]).not_to include(match(/icon\.png/))
      expect(result[:image_urls]).not_to include(match(/ads\.thirdparty\.test/))
    end

    it "ignores data-width/data-height attributes and preserves flyers, and ignores src= inside quoted attributes" do
      html = <<~HTML
        <html><body>
          <img src="/flyers/term4.webp" data-width="200" data-height="200">
          <img src="/flyers/real.png" alt='src="https://evil.example/x.png"'>
          <img src="/flyers/data-src.png" data-src="https://evil.example/y.png">
          <p>Upcoming events</p>
        </body></html>
      HTML

      result = extractor.extract!(html, source_url: "https://school.example.edu.au/enews?nid=1")
      expect(result[:image_urls]).to include("https://school.example.edu.au/flyers/term4.webp")
      expect(result[:image_urls]).to include("https://school.example.edu.au/flyers/real.png")
      expect(result[:image_urls]).to include("https://school.example.edu.au/flyers/data-src.png")
      expect(result[:image_urls]).not_to include(match(/evil\.example/))
    end

    it "returns no candidate images for non-HTTPS source URLs and skips non-443 image URLs" do
      html = <<~HTML
        <html><body>
          <img src="/flyers/term4.webp" width="600" height="400">
          <img src="https://school.example.edu.au:8443/flyer.png" width="600" height="400">
          <p>Upcoming events</p>
        </body></html>
      HTML
      expect(extractor.extract!(html, source_url: "http://school.example.edu.au/enews")[:image_urls]).to eq([])
      expect(extractor.extract!(html, source_url: "https://school.example.edu.au/enews")[:image_urls])
        .to eq(["https://school.example.edu.au/flyers/term4.webp"])
    end

    it "scrubs invalid UTF-8 bytes from binary HTML payloads instead of raising ArgumentError" do
      raw_html = "<html><body><p>Parent\x92s Night &amp; Caf\xE9</p></body></html>".b
      result = extractor.extract!(raw_html)

      expect(result[:text]).to eq("Parents Night & Caf")
    end

    it "rescues Regexp::TimeoutError as HtmlExtractionError" do
      allow(extractor).to receive(:strip_comments_and_noise).and_raise(Regexp::TimeoutError, "timeout")

      expect { extractor.extract!("<html><body><p>Hello</p></body></html>") }
        .to raise_error(SchoolBell::Ingestion::HtmlExtractionError, /timed out/i)
    end
  end
end
