# frozen_string_literal: true

require "spec_helper"
require "digest"
require "fileutils"
require "tmpdir"
require_relative "../../lib/security/static_assets"

RSpec.describe SchoolBell::Security::StaticAssets do
  describe ".include?" do
    it "matches exact allowlisted asset paths" do
      expect(described_class.include?("/js/app.js")).to be(true)
      expect(described_class.include?("/css/base.css")).to be(true)
      expect(described_class.include?("/js/does-not-exist.js")).to be(false)
    end
  end

  describe ".build_digests" do
    it "builds 12-char SHA-256 digests for nested files under the given dir" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "css", "nested"))
        File.write(File.join(dir, "css", "base.css"), "css-body")
        File.write(File.join(dir, "css", "nested", "app.js"), "js-body")

        expect(described_class.build_digests(dir)).to eq(
          "/css/base.css" => Digest::SHA256.hexdigest("css-body")[0, 12],
          "/css/nested/app.js" => Digest::SHA256.hexdigest("js-body")[0, 12]
        )
      end
    end

    it "excludes symlinked files" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "real.css"), "css-body")
        File.symlink("real.css", File.join(dir, "link.css"))

        expect(described_class.build_digests(dir).keys).to eq(["/real.css"])
      end
    end

    it "returns an empty hash for a missing dir" do
      Dir.mktmpdir do |dir|
        expect(described_class.build_digests(File.join(dir, "missing"))).to eq({})
      end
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

    it "resolves non-canonical paths via their canonical form by default" do
      versioned = described_class.versioned_path("/js/app.js")
      expect(described_class.versioned_path("//js//app.js")).to eq(versioned)
      expect(described_class.versioned_path("/js/../js/app.js")).to eq(versioned)
    end

    it "raises KeyError in strict mode on a total miss and resolves canonical hits" do
      expect { described_class.versioned_path("/js/unknown.js", strict: true) }.to raise_error(KeyError)
      expect(described_class.versioned_path("//js//app.js", strict: true))
        .to eq(described_class.versioned_path("/js/app.js"))
    end
  end
end
