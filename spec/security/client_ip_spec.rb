# frozen_string_literal: true

require "spec_helper"
require "logger"
require_relative "../../lib/security/client_ip"
require_relative "../support/rack_middleware_helpers"

RSpec.describe SchoolBell::Security::ClientIp do
  include RackMiddlewareHelpers

  describe ".client_ip" do
    def req_with_xff(xff, ip:)
      env = xff.nil? ? {} : { "HTTP_X_FORWARDED_FOR" => xff }
      instance_double(Rack::Request, env: env, ip: ip)
    end

    it "trusts only the rightmost IP from X-Forwarded-For or falls back to req.ip" do
      expect(described_class.client_ip(req_with_xff("1.2.3.4, 203.0.113.9", ip: "10.0.0.1"))).to eq("203.0.113.9")
      expect(described_class.client_ip(req_with_xff(" , ", ip: "10.0.0.2"))).to eq("10.0.0.2")
      expect(described_class.client_ip(req_with_xff(nil, ip: "10.0.0.1"))).to eq("10.0.0.1")
      # Without a value to count by, the limits would stop counting this client.
      expect(described_class.client_ip(req_with_xff("garbage", ip: "garbage"))).to eq("garbage")
    end

    it "ignores untrusted leftward hops and uses the rightmost appended IP" do
      req = req_with_xff("198.51.100.1, 203.0.113.9, 10.0.0.1", ip: "127.0.0.1")
      expect(described_class.client_ip(req, trusted_hops: 1)).to eq("10.0.0.1")
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("10.0.0.1")
      expect(described_class.client_ip(req, trusted_hops: 5)).to eq("10.0.0.1")
    end

    it "returns the trustworthy rightmost IP for direct run.app requests with spoofed XFF" do
      req = req_with_xff("198.51.100.77, 203.0.113.10", ip: "203.0.113.10")
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("203.0.113.10")
    end

    it "steps back one hop only when the rightmost entry is in configured trusted proxy CIDRs" do
      req = req_with_xff("198.51.100.77, 203.0.113.10, 10.0.0.5", ip: "10.0.0.5")
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"])
      ).to eq("203.0.113.10")
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["192.0.2.0/24"])
      ).to eq("10.0.0.5")
    end

    it "normalizes IPv4-mapped IPv6 entries and ignores blank/invalid trusted proxy CIDRs" do
      mapped = req_with_xff("::ffff:203.0.113.10", ip: "127.0.0.1")
      expect(described_class.client_ip(mapped)).to eq("203.0.113.10")

      req = req_with_xff("198.51.100.1, 10.0.0.5", ip: "10.0.0.5")
      expect(
        described_class.client_ip(req, trusted_hops: 2,
                                       trusted_proxy_cidrs: ["", "not-a-cidr", "10.0.0.0/8"])
      ).to eq("198.51.100.1")
    end

    # One home connection has a whole /64, and can use a new address for every request.
    it "counts every address of one IPv6 connection as the same client" do
      clients = %w[2001:db8:77:2::1 2001:db8:77:2:ffff::2 2001:db8:77:3::1].map do |address|
        req = req_with_xff("#{address}, 10.0.0.5", ip: "10.0.0.5")
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"])
      end

      expect(clients).to eq(%w[2001:db8:77:2:: 2001:db8:77:2:: 2001:db8:77:3::])
      expect(described_class.client_ip(req_with_xff(nil, ip: "2001:db8:77:2::9"))).to eq("2001:db8:77:2::")
    end

    it "resolves the correct hop from a crafted 2000-entry XFF without parsing every entry" do
      long_xff = (["203.0.113.99"] + (["198.51.100.1"] * 2000) + ["10.0.0.5"]).join(", ")
      req = req_with_xff(long_xff, ip: "10.0.0.5")
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"])
      ).to eq("198.51.100.1")
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("10.0.0.5")
    end

    it "still resolves the stepped IP when the shadow logger raises" do
      logger = raising_logger(:info)
      req = req_with_xff("198.51.100.77, 10.0.0.5", ip: "10.0.0.5")
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: ["10.0.0.0/8"], logger: logger)
      ).to eq("198.51.100.77")
    end

    it "does not step left from public DNS resolver ranges removed from the trusted proxy snapshot" do
      snapshot = File.read(File.expand_path("../../config/trusted_proxy_cidrs.txt", __dir__))
                     .lines.map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
      expect(snapshot).not_to include("8.8.8.0/24", "8.8.4.0/24")

      req = req_with_xff("203.0.113.99, 8.8.8.8", ip: "8.8.8.8")
      expect(
        described_class.client_ip(req, trusted_hops: 2, trusted_proxy_cidrs: snapshot)
      ).to eq("8.8.8.8")
    end

    it "validates IP entries and falls back to req.ip when no valid XFF entries exist" do
      req = req_with_xff("not-an-ip, 203.0.113.10", ip: "203.0.113.10")
      expect(described_class.client_ip(req, trusted_hops: 2)).to eq("203.0.113.10")

      bad = req_with_xff("garbage", ip: "192.0.2.5")
      expect(described_class.client_ip(bad)).to eq("192.0.2.5")
    end
  end
end
