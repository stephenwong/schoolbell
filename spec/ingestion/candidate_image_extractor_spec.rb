# frozen_string_literal: true

require "spec_helper"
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

  it "does not apply named-entity decoding to image src attributes" do
    html = page_with_images(img_tag("/flyers/range&ndash;1.webp", 'width="800" height="600"'))

    expect(described_class.new.extract_candidate_images(html, source_url))
      .to eq(["https://school.example.edu.au/flyers/range&ndash;1.webp"])
  end
end
