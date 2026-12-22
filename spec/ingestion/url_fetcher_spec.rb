# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/ingestion/url_fetcher"

URL_FETCHER_NET_HTTP_SETTERS = %i[
  use_ssl= verify_mode= min_version= open_timeout= read_timeout= ipaddr= max_retries=
].freeze

RSpec.describe SchoolBell::Ingestion::UrlFetcher do
  let(:public_ip) { "93.184.216.34" }
  let(:resolver) { instance_double(Resolv::DNS) }
  let(:fetcher) { described_class.new(resolver: resolver) }

  before do
    WebMock.disable_net_connect!
    allow(resolver).to receive(:getaddresses).and_return([Resolv::IPv4.create(public_ip)])
  end

  def stub_net_http_setters(http_double)
    URL_FETCHER_NET_HTTP_SETTERS.each { |setter| allow(http_double).to receive(setter) }
  end

  def raw_http_double
    http_double = instance_double(Net::HTTP)
    allow(Net::HTTP).to receive(:new).and_return(http_double)
    stub_net_http_setters(http_double)
    http_double
  end

  def stub_streaming_http(content_type:, chunks:, headers: {}, host: nil)
    http_double = instance_double(Net::HTTP)
    new_stub = allow(Net::HTTP).to receive(:new)
    new_stub = new_stub.with(host, 443) if host
    new_stub.and_return(http_double)
    stub_net_http_setters(http_double)
    allow(http_double).to receive(:use_ssl=).with(true) if host

    response = build_streaming_response(content_type: content_type, chunks: chunks, headers: headers)
    allow(http_double).to receive(:start).and_yield(http_double)
    allow(http_double).to receive(:request).and_yield(response)
    http_double
  end

  def build_streaming_response(content_type:, chunks:, headers:)
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response["Content-Type"] = content_type
    headers.each { |k, v| response[k] = v }
    allow(response).to receive(:read_body) { |&blk| chunks.each(&blk) }
    response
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

    it "rejects URLs containing userinfo" do
      expect { fetcher.fetch("https://user:pass@example.com/newsletter.html") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /userinfo/i)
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
      "::ffff:0.0.0.1",
      "224.0.0.1",
      "240.0.0.1",
      "192.0.0.1",
      "192.0.2.1",
      "198.18.0.1",
      "198.51.100.1",
      "203.0.113.1",
      "::93.184.216.34",
      "64:ff9b::93.184.216.34",
      "64:ff9b:1::1",
      "100::1",
      "2001::1",
      "2001:db8::1",
      "2002:5db8:d822::1",
      "fec0::1",
      "ff02::1"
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
    it "fetches a valid HTML newsletter over HTTPS using a single DNS lookup and pinned IP" do
      html_body = "<!DOCTYPE html><html><body><h1>Term 4 Newsletter</h1></body></html>"
      stub_request(:get, "https://school.example.edu.au/enews?nid=1")
        .with(headers: { "Host" => "school.example.edu.au", "Accept" => "text/html,application/xhtml+xml" })
        .to_return(status: 200, body: html_body, headers: { "Content-Type" => "text/html; charset=UTF-8" })

      expect(resolver).to receive(:getaddresses).with("school.example.edu.au").once
                                                .and_return([Resolv::IPv4.create(public_ip)])

      result = fetcher.fetch("https://school.example.edu.au/enews?nid=1")
      expect(result).to eq(html_body)
    end

    it "rejects non-HTML Content-Type responses" do
      stub_request(:get, "https://school.example.edu.au/newsletter.pdf")
        .to_return(status: 200, body: "%PDF-1.4\n%%EOF", headers: { "Content-Type" => "application/pdf" })

      expect { fetcher.fetch("https://school.example.edu.au/newsletter.pdf") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /HTML/i)
    end

    it "pins ipaddr= on Net::HTTP" do
      html_body = "<html><body>Newsletter</body></html>"
      http_double = stub_streaming_http(
        content_type: "text/html; charset=UTF-8",
        chunks: [html_body],
        host: "school.example.edu.au"
      )
      expect(http_double).to receive(:ipaddr=).with(public_ip)
      expect(http_double).to receive(:verify_mode=).with(OpenSSL::SSL::VERIFY_PEER)
      expect(http_double).to receive(:min_version=).with(OpenSSL::SSL::TLS1_2_VERSION)

      expect(fetcher.fetch("https://school.example.edu.au/enews?nid=1")).to eq(html_body)
    end
  end

  describe "redirects" do
    it "follows up to 3 redirects and re-validates each hop" do
      stub_request(:get, "https://a.example/1")
        .to_return(status: 302, headers: { "Location" => "https://b.example/2" })
      stub_request(:get, "https://b.example/2")
        .to_return(status: 301, headers: { "Location" => "/3" })
      stub_request(:get, "https://b.example/3")
        .to_return(status: 307, headers: { "Location" => "https://c.example/enews" })
      stub_request(:get, "https://c.example/enews")
        .to_return(status: 200, body: "<html><body>Hi</body></html>", headers: { "Content-Type" => "text/html" })

      expect(fetcher.fetch("https://a.example/1")).to eq("<html><body>Hi</body></html>")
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
    it "aborts streaming when body exceeds 5 MiB even if Content-Length lies" do
      chunk = "A" * (1024 * 1024)
      stub_streaming_http(
        content_type: "text/html",
        chunks: Array.new(6, chunk),
        headers: { "Content-Length" => "100" }
      )

      expect { fetcher.fetch("https://school.example.edu.au/huge") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /size|limit|5/i)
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

  describe "#fetch_image" do
    it "fetches a valid image over HTTPS with SSRF pinning and returns mime_type and data" do
      img_bytes = "RIFF\x12\x00\x00\x00WEBPfake-webp".b
      stub_request(:get, "https://school.example.edu.au/_rimage/media/2/flyer.webp")
        .to_return(status: 200, body: img_bytes, headers: { "Content-Type" => "image/webp" })

      result = fetcher.fetch_image("https://school.example.edu.au/_rimage/media/2/flyer.webp")
      expect(result).to eq(mime_type: "image/webp", data: img_bytes)
    end

    it "rejects non-image Content-Type responses" do
      stub_request(:get, "https://school.example.edu.au/not-an-image")
        .to_return(status: 200, body: "<html></html>", headers: { "Content-Type" => "text/html" })

      expect { fetcher.fetch_image("https://school.example.edu.au/not-an-image") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /image/i)
    end

    it "normalizes uppercase image Content-Type to lowercase" do
      img_bytes = "\x89PNG\r\n\x1a\nfake-png".b
      stub_request(:get, "https://school.example.edu.au/_rimage/media/2/flyer.png")
        .to_return(status: 200, body: img_bytes, headers: { "Content-Type" => "IMAGE/PNG" })

      result = fetcher.fetch_image("https://school.example.edu.au/_rimage/media/2/flyer.png")
      expect(result).to eq(mime_type: "image/png", data: img_bytes)
    end

    it "aborts streaming when image exceeds 2 MiB" do
      chunk = "A" * (1024 * 1024)
      stub_streaming_http(
        content_type: "image/jpeg",
        chunks: Array.new(3, chunk)
      )

      expect { fetcher.fetch_image("https://school.example.edu.au/huge.jpg") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /limit/i)
    end

    it "allows same-host redirects for images" do
      img_bytes = "\x89PNG\r\n\x1a\nfake-png".b
      stub_request(:get, "https://school.example.edu.au/old.png")
        .to_return(status: 302, headers: { "Location" => "https://SCHOOL.EXAMPLE.EDU.AU/new.png" })
      stub_request(:get, "https://school.example.edu.au/new.png")
        .to_return(status: 200, body: img_bytes, headers: { "Content-Type" => "image/png" })

      result = fetcher.fetch_image("https://school.example.edu.au/old.png")
      expect(result).to eq(mime_type: "image/png", data: img_bytes)
    end

    it "rejects cross-origin redirects for images" do
      stub_request(:get, "https://school.example.edu.au/flyer.png")
        .to_return(status: 302, headers: { "Location" => "https://other.example.com/flyer.png" })

      expect { fetcher.fetch_image("https://school.example.edu.au/flyer.png") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, "Cross-origin image redirect is not permitted")
    end
  end

  describe "request hardening and total timeout" do
    it "sends Accept-Encoding: identity on requests" do
      stub_request(:get, "https://school.example.edu.au/enews?nid=1")
        .with(headers: { "Accept-Encoding" => "identity" })
        .to_return(status: 200, body: "<html><body>OK</body></html>", headers: { "Content-Type" => "text/html" })

      expect(fetcher.fetch("https://school.example.edu.au/enews?nid=1")).to eq("<html><body>OK</body></html>")
    end

    it "raises UrlFetchError when total timeout is exceeded across streaming chunks" do
      now = 0.0
      clock = -> { now }
      timed_fetcher = described_class.new(resolver: resolver, clock: clock)

      http_double = raw_http_double

      response = Net::HTTPOK.new("1.1", "200", "OK")
      response["Content-Type"] = "text/html"
      allow(response).to receive(:read_body) do |&blk|
        blk.call("chunk1")
        now += 16.0
        blk.call("chunk2")
      end
      allow(http_double).to receive(:start).and_yield(http_double)
      allow(http_double).to receive(:request).and_yield(response)

      expect { timed_fetcher.fetch("https://school.example.edu.au/slow") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, "Request exceeded total timeout")
    end

    it "raises UrlFetchError when total timeout is exceeded across redirect hops" do
      ticks = [0.0, 1.0, 16.0].each
      clock = -> { ticks.next }
      timed_fetcher = described_class.new(resolver: resolver, clock: clock)

      stub_request(:get, "https://a.example/1")
        .to_return(status: 302, headers: { "Location" => "https://a.example/2" })
      stub_request(:get, "https://a.example/2")
        .to_return(status: 200, body: "<html><body>OK</body></html>", headers: { "Content-Type" => "text/html" })

      expect { timed_fetcher.fetch("https://a.example/1") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, "Request exceeded total timeout")
    end

    it "recomputes remaining time after DNS and clamps timeouts to the deadline" do
      now = 0.0
      clock = -> { now }
      timed_fetcher = described_class.new(resolver: resolver, clock: clock)
      allow(resolver).to receive(:getaddresses) do
        now = 10.0
        [Resolv::IPv4.create(public_ip)]
      end

      http_double = stub_streaming_http(content_type: "text/html", chunks: ["ok"])
      expect(http_double).to receive(:open_timeout=).with(5.0)
      expect(http_double).to receive(:read_timeout=).with(5.0)
      expect(http_double).to receive(:max_retries=).with(0)

      timed_fetcher.fetch("https://school.example.edu.au/enews")
    end

    it "bounds redirect response draining to the deadline and a small byte limit" do
      now = 0.0
      clock = -> { now }
      timed_fetcher = described_class.new(resolver: resolver, clock: clock)
      allow(resolver).to receive(:getaddresses).and_return([Resolv::IPv4.create(public_ip)])

      http_double = raw_http_double
      response = Net::HTTPFound.new("1.1", "302", "Found")
      response["Location"] = "https://school.example.edu.au/next"
      allow(response).to receive(:read_body) do |&blk|
        blk.call("A" * 70_000)
      end
      allow(http_double).to receive(:start).and_yield(http_double)
      allow(http_double).to receive(:request).and_yield(response)

      expect { timed_fetcher.fetch("https://school.example.edu.au/start") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /limit/i)
    end

    it "raises when the deadline expires while draining a redirect response body" do
      now = 0.0
      clock = -> { now }
      timed_fetcher = described_class.new(resolver: resolver, clock: clock)
      allow(resolver).to receive(:getaddresses).and_return([Resolv::IPv4.create(public_ip)])

      http_double = raw_http_double
      response = Net::HTTPFound.new("1.1", "302", "Found")
      response["Location"] = "https://school.example.edu.au/next"
      allow(response).to receive(:read_body) do |&blk|
        blk.call("chunk1")
        now += 20.0
        blk.call("chunk2")
      end
      allow(http_double).to receive(:start).and_yield(http_double)
      allow(http_double).to receive(:request).and_yield(response)

      expect { timed_fetcher.fetch("https://school.example.edu.au/start") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, "Request exceeded total timeout")
    end
  end

  describe "host allowlist, literal blocking, and image magic bytes" do
    let(:logger) { instance_double("Logger", warn: nil) }

    it "rejects trailing-dot hosts, localhost, .local, and raw IP literals before DNS" do
      strict = described_class.new(resolver: resolver, logger: logger)
      %w[
        https://school.example.edu.au./enews
        https://localhost/enews
        https://printer.local/enews
        https://93.184.216.34/enews
        https://2130706433/enews
        https://0x7f000001/enews
        https://[::1]/enews
      ].each do |bad_url|
        expect { strict.fetch(bad_url) }.to raise_error(SchoolBell::Ingestion::UrlFetchError)
      end
      expect(logger).to have_received(:warn).with(hash_including(message: "ssrf_blocked")).at_least(1).times
    end

    it "enforces allowed_hosts for exact and suffix matches" do
      strict = described_class.new(resolver: resolver, allowed_hosts: ["school.example.edu.au", ".cdn.example"],
                                   logger: logger)
      stub_request(:get, "https://school.example.edu.au/ok")
        .to_return(status: 200, body: "<html><body>OK</body></html>", headers: { "Content-Type" => "text/html" })
      stub_request(:get, "https://img.cdn.example/ok")
        .to_return(status: 200, body: "<html><body>OK</body></html>", headers: { "Content-Type" => "text/html" })

      expect(strict.fetch("https://school.example.edu.au/ok")).to include("OK")
      expect(strict.fetch("https://img.cdn.example/ok")).to include("OK")
      expect { strict.fetch("https://evil.example/no") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /allowed hosts/i)
    end

    it "rejects images whose bytes do not match declared Content-Type" do
      stub_request(:get, "https://school.example.edu.au/fake.png")
        .to_return(status: 200, body: "not-a-png", headers: { "Content-Type" => "image/png" })

      expect { fetcher.fetch_image("https://school.example.edu.au/fake.png") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError, /does not match/i)
    end

    it "logs ssrf_blocked through LogRedactor with an event keyword" do
      require "stringio"
      require "json"
      io = StringIO.new
      real_logger = SchoolBell::Security::LogRedactor.new(io: io)
      strict = described_class.new(resolver: resolver, logger: real_logger)

      expect { strict.fetch("https://localhost/enews") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
      payload = JSON.parse(io.string)
      expect(payload["event"]).to eq("ssrf_blocked")
      expect(payload["reason"]).to eq("blocked_host")
      expect(payload["host"]).to eq("localhost")
    end
  end

  describe "final URL reporting" do
    it "fetch_with_final_url returns data and the final URL after a cross-host redirect, fetch delegates" do
      stub_request(:get, "https://www.school.example.edu.au/enews")
        .to_return(status: 301, headers: { "Location" => "https://school.example.edu.au/enews" })
      stub_request(:get, "https://school.example.edu.au/enews")
        .to_return(status: 200, body: "<html><body>Final</body></html>", headers: { "Content-Type" => "text/html" })

      result = fetcher.fetch_with_final_url("https://www.school.example.edu.au/enews")
      expect(result).to eq(data: "<html><body>Final</body></html>",
                           final_url: "https://school.example.edu.au/enews")
      expect(fetcher.fetch("https://www.school.example.edu.au/enews")).to eq("<html><body>Final</body></html>")
    end
  end

  describe "declared charset transcoding (HTML profile)" do
    it "transcodes ISO-8859-1 declared bytes to UTF-8 including curly quotes" do
      body_bytes = "<html><body><p>Caf\xE9 \x93Night\x94</p></body></html>".b
      stub_request(:get, "https://school.example.edu.au/enews-iso")
        .to_return(status: 200, body: body_bytes,
                   headers: { "Content-Type" => "text/html; charset=ISO-8859-1" })

      result = fetcher.fetch("https://school.example.edu.au/enews-iso")
      expect(result.encoding).to eq(Encoding::UTF_8)
      expect(result).to eq("<html><body><p>Café “Night”</p></body></html>")
    end

    it "tolerates quoted, spaced, uppercase charset declarations" do
      body_bytes = "<html><body><p>Caf\xE9</p></body></html>".b
      stub_request(:get, "https://school.example.edu.au/enews-cp1252")
        .to_return(status: 200, body: body_bytes,
                   headers: { "Content-Type" => 'text/html; CHARSET = "Windows-1252"' })

      expect(fetcher.fetch("https://school.example.edu.au/enews-cp1252"))
        .to eq("<html><body><p>Café</p></body></html>")
    end

    it "transcodes UTF-16LE declared bodies to UTF-8" do
      body = "<html><body><p>Hi all</p></body></html>".encode(Encoding::UTF_16LE)
      stub_request(:get, "https://school.example.edu.au/enews-16")
        .to_return(status: 200, body: body, headers: { "Content-Type" => "text/html; charset=UTF-16LE" })

      expect(fetcher.fetch("https://school.example.edu.au/enews-16"))
        .to eq("<html><body><p>Hi all</p></body></html>")
    end

    it "transcodes bare UTF-16 by BOM sniffing (BE BOM and no-BOM LE)" do
      be_body = "\xFE\xFF".b + "<html><body><p>BE</p></body></html>".encode(Encoding::UTF_16BE).b
      stub_request(:get, "https://school.example.edu.au/enews-16be")
        .to_return(status: 200, body: be_body, headers: { "Content-Type" => "text/html; charset=UTF-16" })
      le_body = "<html><body><p>LE</p></body></html>".encode(Encoding::UTF_16LE)
      stub_request(:get, "https://school.example.edu.au/enews-16le")
        .to_return(status: 200, body: le_body, headers: { "Content-Type" => "text/html; charset=utf-16" })

      expect(fetcher.fetch("https://school.example.edu.au/enews-16be")).to eq("<html><body><p>BE</p></body></html>")
      expect(fetcher.fetch("https://school.example.edu.au/enews-16le")).to eq("<html><body><p>LE</p></body></html>")
    end

    it "transcodes bare UTF-16LE bodies identified by BOM" do
      body_bytes = "\xFF\xFE".b + "<html><body><p>LE BOM</p></body></html>".encode(Encoding::UTF_16LE).b
      stub_request(:get, "https://school.example.edu.au/enews-16lebom")
        .to_return(status: 200, body: body_bytes, headers: { "Content-Type" => "text/html; charset=UTF-16" })

      expect(fetcher.fetch("https://school.example.edu.au/enews-16lebom"))
        .to eq("<html><body><p>LE BOM</p></body></html>")
    end

    it "leaves bodies with absent or unsupported charsets unchanged" do
      body_bytes = "<html><body><p>Caf\xE9</p></body></html>".b
      stub_request(:get, "https://school.example.edu.au/enews-unknown")
        .to_return(status: 200, body: body_bytes,
                   headers: { "Content-Type" => "text/html; charset=x-made-up-encoding" })

      expect(fetcher.fetch("https://school.example.edu.au/enews-unknown")).to eq(body_bytes)
    end
  end

  describe "deadline enforcement for DNS and header phases" do
    it "times out a blocking resolver within the deadline instead of waiting for it" do
      allow(resolver).to receive(:getaddresses) do
        sleep 2.0
        [Resolv::IPv4.create(public_ip)]
      end
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.3
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { fetcher.fetch("https://school.example.edu.au/enews", deadline: deadline) }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.0
    end

    it "times out a request that never yields a response within the deadline" do
      http_double = raw_http_double
      allow(http_double).to receive(:start).and_yield(http_double)
      allow(http_double).to receive(:request) { sleep 2.0 }
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.3
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { fetcher.fetch("https://school.example.edu.au/enews", deadline: deadline) }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.0
    end
  end

  describe "fallback across validated IPs" do
    let(:second_ip) { "93.184.216.35" }

    def pinned_http_double
      http_double = instance_double(Net::HTTP)
      stub_net_http_setters(http_double)
      http_double
    end

    it "retries the next validated IP on a pre-yield connect failure with a fresh Net::HTTP" do
      allow(resolver).to receive(:getaddresses)
        .and_return([Resolv::IPv4.create(public_ip), Resolv::IPv4.create(second_ip)])
      first = pinned_http_double
      second = pinned_http_double
      allow(first).to receive(:start).and_raise(Errno::ECONNREFUSED)
      response = build_streaming_response(content_type: "text/html", chunks: ["<html><body>Second IP</body></html>"],
                                          headers: {})
      allow(second).to receive(:start).and_yield(second)
      allow(second).to receive(:request).and_yield(response)
      doubles = [first, second]
      allow(Net::HTTP).to receive(:new) { doubles.shift || second }

      expect(fetcher.fetch("https://school.example.edu.au/enews")).to eq("<html><body>Second IP</body></html>")
    end

    it "retries the next validated IP when the first attempt times out before yielding" do
      allow(resolver).to receive(:getaddresses)
        .and_return([Resolv::IPv4.create(public_ip), Resolv::IPv4.create(second_ip)])
      first = pinned_http_double
      second = pinned_http_double
      allow(first).to receive(:start).and_raise(Timeout::Error, "timed out")
      response = build_streaming_response(content_type: "text/html", chunks: ["<html><body>Second IP</body></html>"],
                                          headers: {})
      allow(second).to receive(:start).and_yield(second)
      allow(second).to receive(:request).and_yield(response)
      doubles = [first, second]
      allow(Net::HTTP).to receive(:new) { doubles.shift || second }

      expect(fetcher.fetch("https://school.example.edu.au/enews")).to eq("<html><body>Second IP</body></html>")
    end

    def stub_first_ip_failing_with(error)
      allow(resolver).to receive(:getaddresses)
        .and_return([Resolv::IPv4.create(public_ip), Resolv::IPv4.create(second_ip)])
      first = pinned_http_double
      second = pinned_http_double
      allow(first).to receive(:start).and_raise(error)
      response = build_streaming_response(content_type: "text/html", chunks: ["<html><body>Second IP</body></html>"],
                                          headers: {})
      allow(second).to receive(:start).and_yield(second)
      allow(second).to receive(:request).and_yield(response)
      doubles = [first, second]
      allow(Net::HTTP).to receive(:new) { doubles.shift || second }
    end

    it "retries the next validated IP on a pre-yield EOFError connect failure" do
      stub_first_ip_failing_with(EOFError)

      expect(fetcher.fetch("https://school.example.edu.au/enews")).to eq("<html><body>Second IP</body></html>")
    end

    it "retries the next validated IP on a pre-yield EPIPE connect failure" do
      stub_first_ip_failing_with(Errno::EPIPE)

      expect(fetcher.fetch("https://school.example.edu.au/enews")).to eq("<html><body>Second IP</body></html>")
    end

    it "does not retry the next IP after the response block has yielded" do
      allow(resolver).to receive(:getaddresses)
        .and_return([Resolv::IPv4.create(public_ip), Resolv::IPv4.create(second_ip)])
      first = pinned_http_double
      allow(first).to receive(:start).and_yield(first)
      response = Net::HTTPOK.new("1.1", "200", "OK")
      response["Content-Type"] = "text/html"
      allow(response).to receive(:read_body).and_raise(Errno::ECONNRESET)
      allow(first).to receive(:request).and_yield(response)
      allow(Net::HTTP).to receive(:new).and_return(first)

      expect { fetcher.fetch("https://school.example.edu.au/enews") }
        .to raise_error(SchoolBell::Ingestion::UrlFetchError)
      expect(Net::HTTP).to have_received(:new).once
    end
  end
end
