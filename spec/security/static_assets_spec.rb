# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/static_assets"

RSpec.describe SchoolBell::Security::StaticAssets do
  describe ".include?" do
    it "matches exact allowlisted asset paths" do
      expect(described_class.include?("/js/app.js")).to be(true)
      expect(described_class.include?("/css/base.css")).to be(true)
      expect(described_class.include?("/js/does-not-exist.js")).to be(false)
    end
  end

  describe ".versioned_path" do
    it "appends a stable 12-char sha256 hex digest query parameter for allowlisted assets" do
      versioned = described_class.versioned_path("/js/app.js")
      expect(versioned).to match(%r{\A/js/app\.js\?v=[a-f0-9]{12}\z})
      expect(described_class.versioned_path("/js/app.js")).to eq(versioned)
    end

    it "returns the original path unchanged for unknown paths" do
      expect(described_class.versioned_path("/js/unknown.js")).to eq("/js/unknown.js")
    end
  end
end
