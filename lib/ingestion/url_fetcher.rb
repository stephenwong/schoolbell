# frozen_string_literal: true

require "ipaddr"
require "net/http"
require "resolv"
require "uri"

module SchoolBell
  module Ingestion
    class UrlFetchError < StandardError; end

    class UrlFetcher
      MAX_BYTES = 10 * 1024 * 1024
      MAX_REDIRECTS = 3
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 30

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
        uri = parse_and_validate_uri(url)
        pinned_ip = resolve_and_validate_ip(uri.host)
        perform_request(uri, pinned_ip, redirects_remaining)
      rescue UrlFetchError
        raise
      rescue StandardError => e
        raise UrlFetchError, "Failed to fetch URL: #{e.class}"
      end

      private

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

      def perform_request(uri, pinned_ip, redirects_remaining)
        http = build_http(uri, pinned_ip)
        request = Net::HTTP::Get.new(uri.request_uri)
        request["Host"] = uri.host

        http.start do |conn|
          conn.request(request) do |response|
            return handle_response(uri, response, redirects_remaining)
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

      def handle_response(uri, response, redirects_remaining)
        if response.is_a?(Net::HTTPRedirection)
          raise UrlFetchError, "Too many redirects" if redirects_remaining <= 0

          location = response["Location"]
          raise UrlFetchError, "Redirect missing Location header" if location.nil? || location.empty?

          next_url = URI.join(uri.to_s, location).to_s
          return fetch(next_url, redirects_remaining: redirects_remaining - 1)
        end

        raise UrlFetchError, "Unexpected HTTP status #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        read_bounded_body(response)
      end

      def read_bounded_body(response)
        buffer = String.new(encoding: Encoding::BINARY)
        response.read_body do |chunk|
          if buffer.bytesize + chunk.bytesize > MAX_BYTES
            raise UrlFetchError, "Response body exceeded #{MAX_BYTES} byte limit"
          end

          buffer << chunk
        end
        buffer
      end
    end
  end
end
