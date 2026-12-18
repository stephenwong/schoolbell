# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/ingestion/url_fetcher"

RSpec.describe SchoolBell::Ingestion::UrlFetcher do
  let(:public_ip) { "93.184.216.34" }
  let(:resolver) { instance_double(Resolv::DNS) }
  let(:fetcher) { described_class.new(resolver: resolver) }

  before do
    WebMock.disable_net_connect!
    allow(resolver).to receive(:getaddresses).and_return([Resolv::IPv4.create(public_ip)])
  end

  describe "URL scheme and port validation" do
    it "rejects non-HTTPS schemes" do
      expect { fetcher.fetch("http://example.com/newsletter.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /HTTPS/)
    end

    it "rejects file:// and ftp:// schemes" do
      expect { fetcher.fetch("file:///etc/passwd") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /HTTPS/)
      expect { fetcher.fetch("ftp://example.com/a.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /HTTPS/)
    end

    it "rejects non-443 ports" do
      expect { fetcher.fetch("https://example.com:8443/newsletter.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /443/)
    end

    it "rejects malformed URLs or missing host" do
      expect { fetcher.fetch("not a url") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
      expect { fetcher.fetch("https:///path") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
    end
  end

  describe "SSRF IP validation" do
    it "rejects when DNS returns no addresses" do
      allow(resolver).to receive(:getaddresses).and_return([])
      expect { fetcher.fetch("https://example.com/a.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /resolve/i)
    end

    [
      "127.0.0.1",
      "127.255.255.254",
      "10.0.0.1",
      "172.16.0.1",
      "172.31.255.255",
      "192.168.1.1",
      "169.254.169.254",
      "100.64.0.1",
      "100.127.255.254",
      "0.0.0.0",
      "0.1.2.3",
      "::1",
      "::",
      "fe80::1",
      "fc00::1",
      "fd12:3456:789a::1",
      "::ffff:127.0.0.1",
      "::ffff:10.0.0.1",
      "::ffff:169.254.169.254",
      "::ffff:192.168.1.1",
      "::ffff:100.64.0.1",
      "::ffff:0.0.0.1"
    ].each do |blocked_ip|
      it "rejects blocked IP #{blocked_ip}" do
        addr = blocked_ip.include?(":") ? Resolv::IPv6.create(blocked_ip) : Resolv::IPv4.create(blocked_ip)
        allow(resolver).to receive(:getaddresses).and_return([addr])

        expect { fetcher.fetch("https://evil.example/newsletter.pdf") }
          .to raise_error(SchoolBell::Ingestion::UrlFetchError, /blocked|private|disallowed/i)
      end
    end

    it "rejects if any resolved IP in a multi-record response is blocked" do
      allow(resolver).to receive(:getaddresses).and_return([
                                                             Resolv::IPv4.create(public_ip),
                                                             Resolv::IPv4.create("10.0.0.5")
                                                           ])

      expect { fetcher.fetch("https://dual.example/newsletter.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
    end
  end

  describe "fetching and IP pinning" do
    it "fetches a valid PDF over HTTPS using a single DNS lookup and pinned IP" do
      pdf_body = "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF"
      stub_request(:get, "https://school.example.edu.au/newsletter.pdf")
        .with(headers: { "Host" => "school.example.edu.au" })
        .to_return(status: 200, body: pdf_body, headers: { "Content-Type" => "application/pdf" })

      expect(resolver).to receive(:getaddresses).with("school.example.edu.au").once
                                                .and_return([Resolv::IPv4.create(public_ip)])

      result = fetcher.fetch("https://school.example.edu.au/newsletter.pdf")
      expect(result).to eq(pdf_body)
    end

    it "pins ipaddr= on Net::HTTP" do
      pdf_body = "%PDF-1.4\n%%EOF"
      http_double = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).with("school.example.edu.au", 443).and_return(http_double)
      allow(http_double).to receive(:use_ssl=).with(true)
      allow(http_double).to receive(:open_timeout=)
      allow(http_double).to receive(:read_timeout=)
      expect(http_double).to receive(:ipaddr=).with(public_ip)

      response = Net::HTTPOK.new("1.1", "200", "OK")
      allow(response).to receive(:read_body).and_yield(pdf_body)
      allow(http_double).to receive(:start).and_yield(http_double)
      allow(http_double).to receive(:request).and_yield(response)

      expect(fetcher.fetch("https://school.example.edu.au/newsletter.pdf")).to eq(pdf_body)
    end
  end

  describe "redirects" do
    it "follows up to 3 redirects and re-validates each hop" do
      stub_request(:get, "https://a.example/1.pdf")
        .to_return(status: 302, headers: { "Location" => "https://b.example/2.pdf" })
      stub_request(:get, "https://b.example/2.pdf")
        .to_return(status: 301, headers: { "Location" => "/3.pdf" })
      stub_request(:get, "https://b.example/3.pdf")
        .to_return(status: 307, headers: { "Location" => "https://c.example/final.pdf" })
      stub_request(:get, "https://c.example/final.pdf")
        .to_return(status: 200, body: "%PDF-1.4\n%%EOF")

      expect(fetcher.fetch("https://a.example/1.pdf")).to eq("%PDF-1.4\n%%EOF")
    end

    it "raises when exceeding 3 redirect hops" do
      stub_request(:get, "https://a.example/1").to_return(status: 302, headers: { "Location" => "https://a.example/2" })
      stub_request(:get, "https://a.example/2").to_return(status: 302, headers: { "Location" => "https://a.example/3" })
      stub_request(:get, "https://a.example/3").to_return(status: 302, headers: { "Location" => "https://a.example/4" })
      stub_request(:get, "https://a.example/4").to_return(status: 302, headers: { "Location" => "https://a.example/5" })

      expect { fetcher.fetch("https://a.example/1") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /redirect/i)
    end

    it "rejects redirect to a private IP" do
      stub_request(:get, "https://public.example/start")
        .to_return(status: 302, headers: { "Location" => "https://internal.example/secret" })

      allow(resolver).to receive(:getaddresses).with("public.example")
                                               .and_return([Resolv::IPv4.create(public_ip)])
      allow(resolver).to receive(:getaddresses).with("internal.example")
                                               .and_return([Resolv::IPv4.create("169.254.169.254")])

      expect { fetcher.fetch("https://public.example/start") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /blocked|private|disallowed/i)
    end

    it "rejects redirect to http://" do
      stub_request(:get, "https://public.example/start")
        .to_return(status: 302, headers: { "Location" => "http://public.example/insecure" })

      expect { fetcher.fetch("https://public.example/start") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /HTTPS/)
    end

    it "rejects redirect without Location header" do
      stub_request(:get, "https://public.example/start").to_return(status: 302, headers: {})

      expect { fetcher.fetch("https://public.example/start") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /Location/)
    end
  end

  describe "streaming size limit and HTTP errors" do
    it "aborts streaming when body exceeds 10 MiB even if Content-Length lies" do
      chunk = "A" * (1024 * 1024)
      http_double = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http_double)
      allow(http_double).to receive(:use_ssl=)
      allow(http_double).to receive(:open_timeout=)
      allow(http_double).to receive(:read_timeout=)
      allow(http_double).to receive(:ipaddr=)

      response = Net::HTTPOK.new("1.1", "200", "OK")
      response["Content-Length"] = "100"
      allow(response).to receive(:read_body) do |&blk|
        11.times { blk.call(chunk) }
      end
      allow(http_double).to receive(:start).and_yield(http_double)
      allow(http_double).to receive(:request).and_yield(response)

      expect { fetcher.fetch("https://school.example.edu.au/huge.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /size|limit|10/i)
    end

    it "raises on non-2xx HTTP status" do
      stub_request(:get, "https://school.example.edu.au/missing.pdf")
        .to_return(status: 404, body: "Not Found")

      expect { fetcher.fetch("https://school.example.edu.au/missing.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /404/)
    end

    it "wraps network/timeout errors in UrlFetchError" do
      stub_request(:get, "https://school.example.edu.au/timeout.pdf").to_timeout

      expect { fetcher.fetch("https://school.example.edu.au/timeout.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
    end
  end
end
