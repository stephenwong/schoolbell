# frozen_string_literal: true

require "ipaddr"
require "net/http"
require "openssl"
require "resolv"
require "uri"

module SchoolBell
  module Ingestion
    class UrlFetchError < StandardError; end

    class UrlFetcher
      MAX_BYTES = 5 * 1024 * 1024
      MAX_IMAGE_BYTES = 2 * 1024 * 1024
      MAX_REDIRECTS = 3
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 30
      DNS_TIMEOUT = 5
      ALLOWED_CONTENT_TYPES = %r{\A(?:text/html|application/xhtml\+xml)\b}i
      ALLOWED_IMAGE_TYPES = %r{\Aimage/(?:webp|png|jpeg|gif)\b}i
      USER_AGENT = "SchoolBell/1.0 (+https://github.com/schoolbell)"

      FetchProfile = Data.define(:accept, :content_type_regex, :max_bytes, :expected_label)
      private_constant :FetchProfile

      HTML_PROFILE = FetchProfile.new(
        accept: "text/html,application/xhtml+xml",
        content_type_regex: ALLOWED_CONTENT_TYPES,
        max_bytes: MAX_BYTES,
        expected_label: "HTML"
      ).freeze
      IMAGE_PROFILE = FetchProfile.new(
        accept: "image/webp,image/png,image/jpeg,image/gif",
        content_type_regex: ALLOWED_IMAGE_TYPES,
        max_bytes: MAX_IMAGE_BYTES,
        expected_label: "image"
      ).freeze
      private_constant :HTML_PROFILE, :IMAGE_PROFILE

      BLOCKED_CIDRS = [
        IPAddr.new("0.0.0.0/8"),
        IPAddr.new("10.0.0.0/8"),
        IPAddr.new("100.64.0.0/10"),
        IPAddr.new("127.0.0.0/8"),
        IPAddr.new("169.254.0.0/16"),
        IPAddr.new("172.16.0.0/12"),
        IPAddr.new("192.0.0.0/24"),
        IPAddr.new("192.0.2.0/24"),
        IPAddr.new("192.168.0.0/16"),
        IPAddr.new("198.18.0.0/15"),
        IPAddr.new("198.51.100.0/24"),
        IPAddr.new("203.0.113.0/24"),
        IPAddr.new("224.0.0.0/4"),
        IPAddr.new("240.0.0.0/4"),
        IPAddr.new("::/96"),
        IPAddr.new("::/128"),
        IPAddr.new("::1/128"),
        IPAddr.new("64:ff9b::/96"),
        IPAddr.new("64:ff9b:1::/48"),
        IPAddr.new("100::/64"),
        IPAddr.new("2001::/32"),
        IPAddr.new("2001:db8::/32"),
        IPAddr.new("2002::/16"),
        IPAddr.new("fc00::/7"),
        IPAddr.new("fe80::/10"),
        IPAddr.new("fec0::/10"),
        IPAddr.new("ff00::/8")
      ].freeze

      def initialize(resolver: nil)
        @resolver = resolver || Resolv::DNS.new
        @resolver.timeouts = DNS_TIMEOUT if @resolver.respond_to?(:timeouts=)
      end

      def fetch(url, redirects_remaining: MAX_REDIRECTS)
        fetch_resource(url, redirects_remaining: redirects_remaining, profile: HTML_PROFILE)[:data]
      end

      def fetch_image(url, redirects_remaining: MAX_REDIRECTS)
        fetch_resource(url, redirects_remaining: redirects_remaining, profile: IMAGE_PROFILE)
      end

      private

      def fetch_resource(url, redirects_remaining:, profile:)
        current_url = url
        remaining = redirects_remaining

        loop do
          uri = parse_and_validate_uri(current_url)
          pinned_ip = resolve_and_validate_ip(uri.host)
          status, payload = perform_request(uri, pinned_ip, remaining, profile)
          return payload if status == :ok

          current_url = payload
          remaining -= 1
        end
      rescue UrlFetchError
        raise
      rescue StandardError => e
        raise UrlFetchError, "Failed to fetch URL: #{e.class}"
      end

      def parse_and_validate_uri(url)
        uri = URI.parse(url.to_s)
        raise UrlFetchError, "Only HTTPS URLs are permitted" unless uri.is_a?(URI::HTTPS)
        raise UrlFetchError, "URL userinfo is not permitted" if uri.userinfo
        raise UrlFetchError, "URL must include a valid host" if uri.host.nil? || uri.host.empty?
        raise UrlFetchError, "Only port 443 is permitted" unless uri.port == 443

        uri
      rescue URI::InvalidURIError
        raise UrlFetchError, "Malformed URL"
      end

      def resolve_and_validate_ip(host)
        addresses = @resolver.getaddresses(host)
        raise UrlFetchError, "Could not resolve host" if addresses.nil? || addresses.empty?

        normalized_ips = addresses.map do |addr|
          ip = IPAddr.new(addr.to_s)
          ip = ip.native if ip.ipv4_mapped?
          raise UrlFetchError, "Resolved IP is in a blocked range" if blocked_ip?(ip)

          ip
        end

        normalized_ips.first.to_s
      end

      def blocked_ip?(ip)
        BLOCKED_CIDRS.any? { |cidr| cidr.include?(ip) }
      end

      def perform_request(uri, pinned_ip, redirects_remaining, profile)
        http = build_http(uri, pinned_ip)
        request = Net::HTTP::Get.new(uri.request_uri)
        request["Host"] = uri.host
        request["Accept"] = profile.accept
        request["User-Agent"] = USER_AGENT

        outcome = nil
        http.start do |conn|
          conn.request(request) do |response|
            outcome = handle_response(uri, response, redirects_remaining, profile)
          end
        end
        outcome
      end

      def build_http(uri, pinned_ip)
        http = Net::HTTP.new(uri.host, 443)
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        http.min_version = OpenSSL::SSL::TLS1_2_VERSION
        http.ipaddr = pinned_ip
        http.open_timeout = OPEN_TIMEOUT
        http.read_timeout = READ_TIMEOUT
        http
      end

      def handle_response(uri, response, redirects_remaining, profile)
        if response.is_a?(Net::HTTPRedirection)
          raise UrlFetchError, "Too many redirects" if redirects_remaining <= 0

          location = response["Location"]
          raise UrlFetchError, "Redirect missing Location header" if location.nil? || location.empty?

          return [:redirect, URI.join(uri.to_s, location).to_s]
        end

        raise UrlFetchError, "Unexpected HTTP status #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        mime_type = validate_content_type!(response, profile.content_type_regex, profile.expected_label)
        [:ok, { mime_type: mime_type, data: read_bounded_body(response, profile.max_bytes) }]
      end

      def validate_content_type!(response, regex, label)
        content_type = response["Content-Type"].to_s.strip
        match = regex.match(content_type)
        raise UrlFetchError, "Expected #{label} Content-Type, got '#{content_type}'" unless match

        match[0].downcase
      end

      def read_bounded_body(response, max_bytes)
        buffer = String.new(encoding: Encoding::BINARY)
        response.read_body do |chunk|
          if buffer.bytesize + chunk.bytesize > max_bytes
            raise UrlFetchError, "Response body exceeded #{max_bytes} byte limit"
          end

          buffer << chunk
        end
        buffer
      end
    end
  end
end
