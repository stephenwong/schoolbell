# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/ingestion/image_picker"

RSpec.describe SchoolBell::Ingestion::ImagePicker do
  def png(width, height)
    { mime_type: "image/png", data: "\x89PNG\r\n\x1A\n".b + [13, "IHDR", width, height].pack("Na4N2") }
  end

  def pick(images)
    asked = []
    picked = described_class.pick(images.keys) do |name|
      asked << name
      images[name]
    end
    [picked.map { |image| images.key(image) }, asked]
  end

  let(:flyer) { png(456, 642) }
  let(:photo) { png(1920, 1440) }

  it "leaves out icons and banners, whatever the page says about them" do
    images = { banner: png(2562, 325), icon: png(129, 123), heading: png(1091, 196), side_strip: png(90, 607),
               flyer: flyer }

    expect(pick(images).first).to eq([:flyer])
  end

  it "puts flyers ahead of photos, and sends them in page order" do
    images = { one: photo, two: png(1920, 2560), three: png(354, 263) }
             .merge((1..5).to_h { |number| [:"flyer#{number}", png(456, 640 + number)] })

    expect(pick(images).first).to eq(%i[one flyer1 flyer2 flyer3 flyer4 flyer5])
  end

  it "fills its places with photos when there are few flyers" do
    images = (1..8).to_h { |number| [:"photo#{number}", png(400 * number, 300 * number)] }.merge(flyer: flyer)

    expect(pick(images).first).to eq(%i[photo1 photo2 photo3 photo4 photo5 flyer])
  end

  it "stops downloading once it has six flyers" do
    images = (1..9).to_h { |number| [number, png(450, 600 + (number * 11))] }

    expect(pick(images)).to eq([[1, 2, 3, 4, 5, 6], [1, 2, 3, 4, 5, 6]])
  end

  it "skips an image that didn't download, and keeps one that doesn't state its size" do
    unknown = { mime_type: "image/webp", data: "not a picture".b }

    expect(pick(missing: nil, unknown: unknown, flyer: flyer).first).to eq(%i[unknown flyer])
  end
end
