# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/static_assets"

RSpec.describe "Page images" do
  let(:public_dir) { SchoolBell::Security::StaticAssets::PUBLIC_DIR }

  it "keeps every photo small enough for a phone connection" do
    sizes = Dir[File.join(public_dir, "images/*.jpg")].to_h { |path| [File.basename(path), File.size(path)] }

    expect(sizes).not_to be_empty
    expect(sizes.select { |_name, bytes| bytes > 150_000 }).to be_empty
  end

  it "links the banner by its current version, so browsers can keep it for a year" do
    css = File.read(File.join(public_dir, "css/base.css"))

    expect(css).to include(%(url("#{SchoolBell::Security::StaticAssets.versioned_path("/images/riso-banner.jpg")}")))
  end
end
