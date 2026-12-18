# frozen_string_literal: true

require "ipaddr"
require "net/http"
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
      ALLOWED_CONTENT_TYPES = %r{\A(?:text/html|application/xhtml\+xml)\b}i
      ALLOWED_IMAGE_TYPES = %r{\A(image/(?:webp|png|jpeg|gif))\b}i
      USER_AGENT = "SchoolBell/1.0 (+https://github.com/schoolbell)"

      BLOCKED_CIDRS = [
        IPAddr.new("0.0.0.0/8"),
        IPAddr.new("10.0.0.0/8"),
        IPAddr.new("100.64.0.0/10"),
        IPAddr.new("127.0.0.0/8"),
        IPAddr.new("169.254.0.0/16"),
        IPAddr.new("172.16.0.0/12"),
        IPAddr.new("192.168.0.0/16"),
        IPAddr.new("::/128"),
        IPAddr.new("::1/128"),
        IPAddr.new("fc00::/7"),
        IPAddr.new("fe80::/10")
      ].freeze

      def initialize(resolver: nil)
        @resolver = resolver || Resolv::DNS.new
      end

      def fetch(url, redirects_remaining: MAX_REDIRECTS)
        fetch_resource(url, redirects_remaining: redirects_remaining,
                            accept: "text/html,application/xhtml+xml",
                            content_type_regex: ALLOWED_CONTENT_TYPES,
                            max_bytes: MAX_BYTES,
                            expected_label: "HTML")[:data]
      end

      def fetch_image(url, redirects_remaining: MAX_REDIRECTS)
        fetch_resource(url, redirects_remaining: redirects_remaining,
                            accept: "image/webp,image/png,image/jpeg,image/gif",
                            content_type_regex: ALLOWED_IMAGE_TYPES,
                            max_bytes: MAX_IMAGE_BYTES,
                            expected_label: "image")
      end

      private

      def fetch_resource(url, redirects_remaining:, **opts)
        uri = parse_and_validate_uri(url)
        pinned_ip = resolve_and_validate_ip(uri.host)
        perform_request(uri, pinned_ip, redirects_remaining, opts)
      rescue UrlFetchError
        raise
      rescue StandardError => e
        raise UrlFetchError, "Failed to fetch URL: #{e.class}"
      end

      def parse_and_validate_uri(url)
        uri = URI.parse(url.to_s)
        raise UrlFetchError, "Only HTTPS URLs are permitted" unless uri.is_a?(URI::HTTPS)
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

      def perform_request(uri, pinned_ip, redirects_remaining, opts)
        http = build_http(uri, pinned_ip)
        request = Net::HTTP::Get.new(uri.request_uri)
        request["Host"] = uri.host
        request["Accept"] = opts[:accept]
        request["User-Agent"] = USER_AGENT

        http.start do |conn|
          conn.request(request) do |response|
            return handle_response(uri, response, redirects_remaining, opts)
          end
        end
      end

      def build_http(uri, pinned_ip)
        http = Net::HTTP.new(uri.host, 443)
        http.use_ssl = true
        http.ipaddr = pinned_ip
        http.open_timeout = OPEN_TIMEOUT
        http.read_timeout = READ_TIMEOUT
        http
      end

      def handle_response(uri, response, redirects_remaining, opts)
        if response.is_a?(Net::HTTPRedirection)
          raise UrlFetchError, "Too many redirects" if redirects_remaining <= 0

          location = response["Location"]
          raise UrlFetchError, "Redirect missing Location header" if location.nil? || location.empty?

          next_url = URI.join(uri.to_s, location).to_s
          return fetch_resource(next_url, redirects_remaining: redirects_remaining - 1, **opts)
        end

        raise UrlFetchError, "Unexpected HTTP status #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        mime_type = validate_content_type!(response, opts[:content_type_regex], opts[:expected_label])
        { mime_type: mime_type, data: read_bounded_body(response, opts[:max_bytes]) }
      end

      def validate_content_type!(response, regex, label)
        content_type = response["Content-Type"].to_s.strip
        match = regex.match(content_type)
        raise UrlFetchError, "Expected #{label} Content-Type, got '#{content_type}'" unless match

        match[1] || content_type.split(";").first.strip.downcase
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
