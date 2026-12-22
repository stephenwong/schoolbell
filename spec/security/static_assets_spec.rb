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

  describe "boot snapshot" do
    it "excludes symlinked files from PATHS" do
      link = File.expand_path("../../public/css/symlink-snapshot-probe.css", __dir__)
      File.symlink("base.css", link)
      assets_path = File.expand_path("../../lib/security/static_assets", __dir__)
      script = "require #{assets_path.inspect}; " \
               "print SchoolBell::Security::StaticAssets.include?('/css/symlink-snapshot-probe.css')"
      output = IO.popen([RbConfig.ruby, "-e", script], &:read)

      expect(output).to eq("false")
    ensure
      File.delete(link) if link && (File.symlink?(link) || File.exist?(link))
    end
  end

  describe ".canonical_path" do
    it "canonicalises redundant segments mirroring Roda public handling" do
      expect(described_class.canonical_path("/css/base.css")).to eq("/css/base.css")
      expect(described_class.canonical_path("//css//base.css")).to eq("/css/base.css")
      expect(described_class.canonical_path("/css/./base.css")).to eq("/css/base.css")
      expect(described_class.canonical_path("/css/../css/base.css")).to eq("/css/base.css")
      expect(described_class.canonical_path("/css/%62ase.css")).to eq("/css/base.css")
      expect(described_class.canonical_path("/css/../../etc/passwd")).to eq("/etc/passwd")
    end

    it "returns nil for NUL-containing and invalid-encoding paths" do
      expect(described_class.canonical_path("/css/base.css%00.png")).to be_nil
      invalid = "/css/\xFF.css".dup.force_encoding("UTF-8")
      expect(described_class.canonical_path(invalid)).to be_nil
    end
  end

  describe ".serve_path?" do
    it "accepts allowlisted assets after canonicalisation" do
      expect(described_class.serve_path?("/css/base.css")).to be(true)
      expect(described_class.serve_path?("//css//base.css")).to be(true)
      expect(described_class.serve_path?("/css/../css/base.css")).to be(true)
    end

    it "rejects dotfiles, traversal escapes, unknown, root, and nil paths" do
      expect(described_class.serve_path?("/.hidden-probe")).to be(false)
      expect(described_class.serve_path?("/css/../../etc/passwd")).to be(false)
      expect(described_class.serve_path?("/js/does-not-exist.js")).to be(false)
      expect(described_class.serve_path?("/")).to be(false)
      expect(described_class.serve_path?(nil)).to be(false)
      expect(described_class.serve_path?("/css/base.css%00.png")).to be(false)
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
