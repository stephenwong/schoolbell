# frozen_string_literal: true

require "spec_helper"
require_relative "../support/processor_time"
require "ingestion/candidate_image_extractor"
require "ingestion/html_extractor"

RSpec.describe SchoolBell::Ingestion::CandidateImageExtractor do
  let(:source_url) { "https://school.example.edu.au/enews?nid=1" }

  def img_tag(src, attrs = "")
    attrs = " #{attrs}" unless attrs.empty?
    %(<img src="#{src}"#{attrs}>)
  end

  def page_with_images(*tags)
    "<html><body>\n  #{tags.join("\n  ")}\n  <p>Upcoming events</p>\n</body></html>"
  end

  it "aliases MAX_IMAGES and MIN_IMAGE_DIMENSION on the HtmlExtractor facade" do
    expect(SchoolBell::Ingestion::HtmlExtractor::MAX_IMAGES).to eq(described_class::MAX_IMAGES)
    expect(SchoolBell::Ingestion::HtmlExtractor::MIN_IMAGE_DIMENSION)
      .to eq(described_class::MIN_IMAGE_DIMENSION)
  end

  it "filters out small icons, external ad domains, and caps candidate images at MAX_IMAGES" do
    tags = [
      img_tag("/_rimage/media/icon.png", 'width="48" height="48"'),
      img_tag("https://ads.thirdparty.test/banner.jpg", 'width="800" height="400"')
    ]
    tags += (1..10).map { |i| img_tag("/_rimage/media/#{i}/flyer.webp", 'width="600" height="400"') }
    html = page_with_images(*tags)

    image_urls = described_class.new.extract_candidate_images(html, source_url)
    expect(image_urls.size).to eq(described_class::MAX_IMAGES)
    expect(image_urls).not_to include(match(/icon\.png/))
    expect(image_urls).not_to include(match(/ads\.thirdparty\.test/))
  end

  it "ignores data-width/data-height attributes and preserves flyers, and ignores src= inside quoted attributes" do
    html = page_with_images(
      img_tag("/flyers/term4.webp", 'data-width="200" data-height="200"'),
      img_tag("/flyers/real.png", %(alt='src="https://evil.example/x.png"')),
      img_tag("/flyers/data-src.png", 'data-src="https://evil.example/y.png"')
    )

    image_urls = described_class.new.extract_candidate_images(html, source_url)
    expect(image_urls).to include("https://school.example.edu.au/flyers/term4.webp")
    expect(image_urls).to include("https://school.example.edu.au/flyers/real.png")
    expect(image_urls).to include("https://school.example.edu.au/flyers/data-src.png")
    expect(image_urls).not_to include(match(/evil\.example/))
  end

  it "returns no candidate images for non-HTTPS source URLs and skips non-443 image URLs" do
    html = page_with_images(
      img_tag("/flyers/term4.webp", 'width="600" height="400"'),
      img_tag("https://school.example.edu.au:8443/flyer.png", 'width="600" height="400"')
    )
    expect(described_class.new.extract_candidate_images(html, "http://school.example.edu.au/enews")).to eq([])
    expect(described_class.new.extract_candidate_images(html, "https://school.example.edu.au/enews"))
      .to eq(["https://school.example.edu.au/flyers/term4.webp"])
  end

  it "still extracts absolute 443 images when the base URL carries a non-443 port or userinfo (#186)" do
    html = page_with_images(
      img_tag("https://school.example.edu.au/flyers/term4.webp", 'width="600" height="400"')
    )

    # The https_uri base predicate deliberately carries no port/userinfo
    # checks (only the resolved-image site enforces 443/no-userinfo).
    expect(described_class.new.extract_candidate_images(html, "https://school.example.edu.au:8443/enews"))
      .to eq(["https://school.example.edu.au/flyers/term4.webp"])
    expect(described_class.new.extract_candidate_images(html, "https://user@school.example.edu.au/enews"))
      .to eq(["https://school.example.edu.au/flyers/term4.webp"])
  end

  it "finds images when > appears in a quoted attribute before src" do
    html = page_with_images('<img alt="a > b" src="/flyers/term4.webp" width="800" height="600">')

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyers/term4.webp"])
  end

  it "keeps wide-short and tall-narrow flyers but still drops true small icons" do
    html = page_with_images(
      img_tag("/flyers/wide-short.webp", 'width="800" height="200"'),
      img_tag("/flyers/tall-narrow.webp", 'width="200" height="800"'),
      img_tag("/flyers/icon.png", 'width="48" height="48"'),
      img_tag("/flyers/width-icon.png", 'width="48"'),
      img_tag("/flyers/height-icon.png", 'height="200"')
    )

    image_urls = described_class.new.extract_candidate_images(html, source_url)
    expect(image_urls).to include("https://school.example.edu.au/flyers/wide-short.webp")
    expect(image_urls).to include("https://school.example.edu.au/flyers/tall-narrow.webp")
    expect(image_urls).not_to include(match(/icon\.png/))
    expect(image_urls).not_to include(match(/width-icon\.png/))
    expect(image_urls).not_to include(match(/height-icon\.png/))
  end

  # Reading a large photo as if it were an address took more memory than the server has.
  it "passes over photos pasted into the page itself" do
    allow(URI).to receive(:join).and_call_original
    html = page_with_images(img_tag("data:image/jpeg;base64,#{"A" * 5_000}"), img_tag("/photo.jpg"))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/photo.jpg"])
    expect(URI).to have_received(:join).once
  end

  it "passes over an address too long to be a file name" do
    html = page_with_images(img_tag("/#{"a" * 5_000}.jpg"), img_tag("/photo.jpg"))
    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/photo.jpg"])
  end

  it "reads the file names that browsers accept" do
    {
      "/Term 4 flyer.png" => "/Term%204%20flyer.png", " /flyer.png " => "/flyer.png",
      "/caf\u00E9 \u2013 menu.png" => "/caf%C3%A9%20%E2%80%93%20menu.png",
      "/flyer[1]|a.png" => "/flyer%5B1%5D%7Ca.png", "/50% off.png" => "/50%25%20off.png",
      "/Term%204.png?w=8&amp;h=6" => "/Term%204.png?w=8&h=6"
    }.each do |src, path|
      expect(described_class.new.extract_candidate_images(page_with_images(img_tag(src)), source_url))
        .to eq(["https://school.example.edu.au#{path}"]), src
    end
  end

  it "passes over an address it can't use" do
    html = page_with_images(img_tag("mailto:office"), img_tag("/flyer.png"))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyer.png"])
  end

  it "leaves out the whole of a sponsor, gallery or menu block, whatever is nested in it" do
    logos = (1..6).map { |number| "<div>#{img_tag("/logo#{number}.png")}</div>" }.join
    ['<div class="sponsors">', '<section class="our-sponsors">', "<DIV id=x CLASS='swiper'>", "<nav>", "<footer>",
     '<header class="top">'].each do |opening|
      name = opening[/\w+/]
      html = page_with_images("#{opening}<#{name}>Thanks to</#{name}>#{logos}</#{name}>", img_tag("/flyer.png"))

      expect(described_class.new.extract_candidate_images(html, source_url))
        .to eq(["https://school.example.edu.au/flyer.png"]), opening
    end
  end

  it "keeps the flyers on a page whose own class mentions sponsors or adverts" do
    ["page has-sponsors", "content no-adverts"].each do |name|
      html = page_with_images(%(<div class="#{name}"><h1>News</h1>), img_tag("/flyer.png"), "</div>")

      expect(described_class.new.extract_candidate_images(html, source_url))
        .to eq(["https://school.example.edu.au/flyer.png"]), name
    end
  end

  # The gallery script turns this into a gallery only once it runs in a browser.
  it "leaves out the photos of a gallery whose script hasn't run" do
    photos = (1..6).map { |number| img_tag("/thumb#{number}.jpg", %(data-image="/big#{number}.jpg")) }.join
    html = page_with_images(%(<div id="gallery-1" style="display:none;">#{photos}</div>), img_tag("/flyer.png"))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyer.png"])
  end

  it "finds a flyer that loads only when it is scrolled to" do
    placeholder = "data:image/gif;base64,R0lGODlhAQABAAAAACw="
    html = page_with_images(
      img_tag(placeholder, 'data-src="/media/one.jpg" width="800" height="600"'),
      '<img class="lazyload" data-src="/media/two.jpg">', img_tag("", 'data-lazy-src="/media/three.jpg"'),
      img_tag("/media/four.jpg", 'data-src="/media/other.jpg"'), img_tag(placeholder, 'data-src="https://evil.example/x.jpg"')
    )

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(%w[one two three four].map { |name| "https://school.example.edu.au/media/#{name}.jpg" })
  end

  it "reads an http image on an https page over https, as a browser does" do
    html = page_with_images(img_tag("http://school.example.edu.au/flyer.png"), img_tag("http://evil.example/x.png"))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyer.png"])
  end

  it "finds the flyer, not the placeholder file, when a script loads it later" do
    html = page_with_images(
      img_tag("/lazy_placeholder.gif", 'data-lazy-type="image" data-src="/media/one.jpg"'),
      img_tag("/media/blurred.jpg", 'class="lazyload" data-src="/media/two.jpg"'),
      img_tag("/media/three.jpg", 'loading="lazy" data-src="/media/three-original.jpg"')
    )

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(%w[one two three].map { |name| "https://school.example.edu.au/media/#{name}.jpg" })
  end

  it "is quick on a page with a great many menus and images" do
    html = page_with_images("<nav></nav><img src=a>" * 30_000, img_tag("/flyer.png"))

    expect(processor_seconds { described_class.new.extract_candidate_images(html, source_url) }).to be < 1.0
  end

  it "keeps the images after a block that is never closed" do
    html = page_with_images("</nav>", '<div class="sponsors">', img_tag("/flyer.png"))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyer.png"])
  end

  it "keeps the flyers around a menu or footer with a sponsor box that is never closed" do
    box = %(#{img_tag("/logo.png")}<div class="sponsors">#{img_tag("/sponsor.png")})
    flyers = [img_tag("/flyer1.png"), img_tag("/flyer2.png")]
    [["<header>#{box}</header>", *flyers], [*flyers, "<footer>#{box}</footer>"]].each do |parts|
      html = page_with_images("<div>", *parts, "</div>")

      expect(described_class.new.extract_candidate_images(html, source_url))
        .to eq(%w[1 2].map { |number| "https://school.example.edu.au/flyer#{number}.png" }), html
    end
  end

  it "leaves out the whole of a header that has one closing tag too many" do
    html = page_with_images("<div><header></div>", img_tag("/logo.png"), "</header>", img_tag("/flyer.png"))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyer.png"])
  end

  it "does not apply named-entity decoding to image src attributes" do
    html = page_with_images(img_tag("/flyers/range&ndash;1.webp", 'width="800" height="600"'))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyers/range&ndash;1.webp"])
  end
end
