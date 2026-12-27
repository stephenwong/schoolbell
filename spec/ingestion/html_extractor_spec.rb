# frozen_string_literal: true

require "spec_helper"
require_relative "../support/processor_time"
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

    it "starts a new line at a line break, however the tag is written" do
      ["<br>", "<br/>", "<BR />", '<br class="x">', '<br style="a>b" />'].each do |tag|
        html = "<html><body><p>Mon 9 March Swimming#{tag}Tue 10 March Athletics</p></body></html>"

        expect(extractor.extract!(html)[:text]).to eq("Mon 9 March Swimming\nTue 10 March Athletics"), tag
      end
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

    it "extracts same-origin flyer image URLs while skipping galleries and footers" do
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

    # An emoji written as two codes decodes to bytes that aren't valid text.
    it "reads a page whose number codes aren't valid characters" do
      ["&#55357;&#56842;", "&#xD83D;&#xDE0A;", "&#xD800;"].each do |codes|
        page = "<html><body><h1>Fun #{codes} day</h1><p>Mufti #{codes} on Friday</p></body></html>"
        result = extractor.extract!(page)

        expect(result.values_at(:heading, :text)).to all(be_valid_encoding)
        expect(result[:heading]).to eq("Fun day")
        expect(result[:text]).to include("Mufti on Friday")
      end
    end

    it "reads the older codes for curly quotes and dashes" do
      codes = "Parents&#146; night 8 &#150; 12 December&#129;"
      result = extractor.extract!("<html><body><h1>#{codes}</h1><p>#{codes} &#147;free&#148;</p></body></html>")

      expect(result[:heading]).to eq("Parents\u2019 night 8 \u2013 12 December")
      expect(result[:text]).to end_with("Parents\u2019 night 8 \u2013 12 December \u201Cfree\u201D")
    end

    # The text up to the next quote mark used to vanish with the tag.
    it "keeps the text after a stray quote mark in a tag" do
      ['<div class="item"">', '<div title="x" ">', "<img alt='Parent's night'>", "<img alt=Parent's>",
       '<a href="/a"" class="b">'].each do |tag|
        html = "<html><body>#{tag}<p>Swimming Tuesday</p>#{tag}<p>Farewell Friday</p></body></html>"

        expect(extractor.extract!(html)[:text]).to include("Swimming Tuesday\nFarewell Friday"), tag
      end
    end

    it "keeps the text after a script, comment or icon, however it is written" do
      ["<script>if (s.indexOf('<!--') > -1) { go(); }</script >", "<!-- <script> -->", "<!-->", "<!--->",
       "<!-- old --!>", "<svg-icon></svg-icon>", '<svg class="x"/>', "<style>a::before { content: '<!--' }</style x>"]
        .each do |markup|
        html = "<html><body>#{markup}<p>Swimming Tuesday</p><!-- end --><svg><path/></svg><p>Farewell</p></body></html>"

        expect(extractor.extract!(html)[:text]).to eq("Swimming Tuesday\nFarewell"), markup
      end
    end

    it "leaves out scripts and styles when an earlier block is never closed" do
      html = "<html><head><!-- <svg><style>p {}</style><script>go()</script><body><p>Swimming Tuesday</p></body></html>"

      expect(extractor.extract!(html)[:text]).to include("Swimming Tuesday")
      expect(extractor.extract!(html)[:text]).not_to match(/go\(\)|p \{\}/)
    end

    it "completes quickly with tens of thousands of icons" do
      html = "<html><body>#{"<svg></svg>" * 40_000}<p>Readable paragraph</p></body></html>"

      expect(processor_seconds { expect(extractor.extract!(html)[:text]).to eq("Readable paragraph") }).to be < 1.0
    end

    describe "a page with its own base address" do
      def image_urls(base)
        html = "<html><head><!-- <base href='/old/'> -->#{base}</head>" \
               "<body><h1>News</h1><img src='assets/flyer.jpg'></body></html>"
        page_url = "https://school.example.edu.au/news/newsletters/week-9"
        described_class.new.extract!(html, source_url: page_url)[:image_urls]
      end

      it "finds images from that address, as a browser does" do
        beside_the_page = "/news/newsletters/assets/flyer.jpg"
        {
          '<base href="https://school.example.edu.au/">' => "/assets/flyer.jpg",
          "<BASE target=_top href='/site/'>" => "/site/assets/flyer.jpg",
          '<base href="http://school.example.edu.au/">' => "/assets/flyer.jpg",
          "" => beside_the_page, "<base target=_blank>" => beside_the_page,
          "<base href='https://school.example.edu.au:port/'>" => beside_the_page,
          "<base href='ftp://school.example.edu.au/files/'>" => beside_the_page,
          "<base href='javascript:void(0)'>" => beside_the_page
        }.each do |base, path|
          expect(image_urls(base)).to eq(["https://school.example.edu.au#{path}"]), base
        end
      end

      it "still reads only images from the newsletter's own site" do
        expect(image_urls('<base href="https://evil.example/">')).to eq([])
        expect(image_urls('<base href="http://evil.example/">')).to eq([])
        expect(image_urls('<base href="http://school.example.edu.au:8080/">')).to eq([])
      end
    end

    it "completes quickly with thousands of icon tags that never end" do
      html = "<html><body><p>Readable paragraph</p>#{"<svg " * 20_000}</body></html>"

      expect(processor_seconds { expect(extractor.extract!(html)[:text]).to eq("Readable paragraph") }).to be < 1.0
    end

    it "completes quickly with thousands of unclosed script tags and keeps readable text" do
      html = "<html><body>#{"<script>" * 20_000}<p>Readable paragraph</p></body></html>"

      expect(processor_seconds { expect(extractor.extract!(html)[:text]).to include("Readable paragraph") }).to be < 1.0
    end

    it "reads the text without the images when finding them takes too long" do
      allow(URI).to receive(:join).and_raise(Regexp::TimeoutError)
      html = '<html><body><p>Readable paragraph</p><img src="/flyers/term4.webp"></body></html>'
      result = extractor.extract!(html, source_url: "https://school.example.edu.au/enews?nid=1")
      expect(result[:text]).to include("Readable paragraph")
      expect(result[:image_urls]).to eq([])
    end
  end
end
