# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/ingestion/image_size"

RSpec.describe SchoolBell::Ingestion::ImageSize do
  # The start of real 300 by 170 pictures, up to where each states its size.
  pictures = {
    "png" =>
      "iVBORw0KGgoAAAANSUhEUgAAASwAAACqCAIAAACYgeVTAAAB",
    "jpeg" =>
      "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAKBueIx4ZKCMgoy0qqC+8P//8Nzc8P////////////////////////////" \
      "//////////////////////////////2wBDAaq0tPDS8P//////////////////////////////////////////////" \
      "////////////////////////////////wAARCACqASwDASI=",
    "progressive jpeg" =>
      "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAKBueIx4ZKCMgoy0qqC+8P//8Nzc8P////////////////////////////" \
      "//////////////////////////////2wBDAaq0tPDS8P//////////////////////////////////////////////" \
      "////////////////////////////////wgARCACqASwDASI=",
    "lossy webp" =>
      "UklGRpQAAABXRUJQVlA4IIgAAABwDgCdASosAaoAP83m8XO/",
    "lossless webp" =>
      "UklGRiYAAABXRUJQVlA4TBkAAAAvK0EqAAfQ//73v/8BAUni",
    "extended webp" =>
      "UklGRvIAAABXRUJQVlA4WAoAAAAIAAAAKwEAqQAAVlA4IIgA"
  }.transform_values { |text| text.unpack1("m") }

  pictures.each do |format, data|
    it "reads the size of a #{format}" do
      expect(described_class.read(data)).to eq([300, 170])
    end

    it "gives no size for a #{format} that is cut short or damaged" do
      expect(described_class.read(data.byteslice(0, 17))).to be_nil
      expect(described_class.read(data.byteslice(0, 12) + ("\x00".b * 40))).to be_nil
    end
  end

  it "gives no size for anything else" do
    [nil, "", "GIF89a", "RIFF", "\xFF\xD8\xFF\xE0\x00\x00".b, "\xFF\xD8\xFF\xFF\xFF".b]
      .each { |data| expect(described_class.read(data)).to be_nil }
  end
end
