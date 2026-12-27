# frozen_string_literal: true

require "ipaddr"
require "net/http"
require "openssl"
require "resolv"
require "timeout"
require "uri"
require_relative "../validation_constants"
require_relative "address_escaping"
require_relative "deadline"
require_relative "errors"
require_relative "url_fetcher/charset"

module SchoolBell
  module Ingestion
    # rubocop:disable-next Metrics/ClassLength
    class UrlFetcher
      MAX_BYTES = ValidationConstants::MAX_NEWSLETTER_HTML_BYTES
      MAX_IMAGE_BYTES = 2 * 1024 * 1024
      MAX_REDIRECTS = 3
      MAX_REDIRECT_BODY_BYTES = 65_536
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 30
      DNS_TIMEOUT = 5
      HTML_TOTAL_TIMEOUT = 15
      IMAGE_TOTAL_TIMEOUT = 8
      ALLOWED_CONTENT_TYPES = %r{\A(?:text/html|application/xhtml\+xml)\b}i
      # The types Gemini reads. It refuses a whole request that has a GIF in it.
      ALLOWED_IMAGE_TYPES = %r{\Aimage/(?:webp|png|jpe?g)\b}i
      # The compression Net::HTTP can unpack. A value that isn't compression at
      # all, such as "UTF-8", is a server mistake that browsers ignore too.
      READABLE_COMPRESSION = %w[gzip x-gzip deflate].freeze
      COMPRESSION_REGEX = /\b(?:br|zstd|gzip|deflate|compress)\b/
      USER_AGENT = "SchoolBell/1.0 (+https://github.com/schoolbell)"
      BLOCKED_HOST_SUFFIXES = %w[.internal .local].freeze
      RAW_NUMERIC_HOST_REGEX = /\A(?:0x[0-9a-f]+|\d+)(?:\.(?:0x[0-9a-f]+|\d+)){0,3}\z/i
      IMAGE_MAGIC_VALIDATORS = {
        "image/png" => ->(data) { data.start_with?("\x89PNG\r\n\x1a\n".b) },
        "image/jpeg" => ->(data) { data.start_with?("\xFF\xD8\xFF".b) },
        "image/webp" => lambda { |data|
          data.bytesize >= 12 && data.start_with?("RIFF".b) && data.byteslice(8, 4) == "WEBP".b
        }
      }.freeze
      CONNECT_FAILURES = [
        Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ETIMEDOUT,
        Errno::ECONNRESET, Errno::EPIPE, EOFError, SocketError, OpenSSL::SSL::SSLError
      ].freeze
      private_constant :CONNECT_FAILURES

      FetchProfile = Data.define(:accept, :content_type_regex, :max_bytes, :expected_label,
                                 :total_timeout, :same_host_redirects, :validate_image_magic, :transcode_charset)
      private_constant :FetchProfile

      HTML_PROFILE = FetchProfile.new(
        accept: "text/html,application/xhtml+xml",
        content_type_regex: ALLOWED_CONTENT_TYPES,
        max_bytes: MAX_BYTES,
        expected_label: "HTML",
        total_timeout: HTML_TOTAL_TIMEOUT,
        same_host_redirects: false,
        validate_image_magic: false,
        transcode_charset: true
      ).freeze
      IMAGE_PROFILE = FetchProfile.new(
        accept: "image/webp,image/png,image/jpeg",
        content_type_regex: ALLOWED_IMAGE_TYPES,
        max_bytes: MAX_IMAGE_BYTES,
        expected_label: "image",
        total_timeout: IMAGE_TOTAL_TIMEOUT,
        same_host_redirects: true,
        validate_image_magic: true,
        transcode_charset: false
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

      def initialize(resolver: nil, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                     allowed_hosts: [], logger: nil)
        @resolver = resolver || Resolv::DNS.new
        @resolver.timeouts = DNS_TIMEOUT if @resolver.respond_to?(:timeouts=)
        @clock = clock
        @allowed_hosts = Array(allowed_hosts).map { |h| h.to_s.strip.downcase }.reject(&:empty?).freeze
        @logger = logger
      end

      def fetch(url, redirects_remaining: MAX_REDIRECTS, deadline: nil)
        fetch_with_final_url(url, redirects_remaining: redirects_remaining, deadline: deadline)[:data]
      end

      def fetch_with_final_url(url, redirects_remaining: MAX_REDIRECTS, deadline: nil)
        result = fetch_resource(url, redirects_remaining: redirects_remaining, profile: HTML_PROFILE,
                                     deadline: deadline)
        { data: result[:data], final_url: result[:final_url] }
      end

      def fetch_image(url, redirects_remaining: MAX_REDIRECTS, deadline: nil)
        result = fetch_resource(url, redirects_remaining: redirects_remaining, profile: IMAGE_PROFILE,
                                     deadline: deadline)
        { mime_type: result[:mime_type], data: result[:data] }
      end

      private

      def fetch_resource(url, redirects_remaining:, profile:, deadline: nil)
        current_url = url
        redirects_left = redirects_remaining
        supplied_deadline = Deadline.coerce(deadline, clock: @clock)
        deadline = if supplied_deadline
                     supplied_deadline.bounded_by(profile.total_timeout)
                   else
                     Deadline.after(profile.total_timeout, clock: @clock)
                   end
        initial_host = nil

        loop do
          check_deadline!(deadline)
          uri = parse_and_validate_uri(current_url)
          initial_host ||= uri.host.downcase
          if profile.same_host_redirects && uri.host.downcase != initial_host
            raise UrlFetchError, "Cross-origin image redirect is not permitted"
          end

          pinned_ips = resolve_and_validate_ips(uri.host, deadline)
          status, payload = perform_request_with_fallback(uri, pinned_ips, redirects_left, profile, deadline)
          return payload.merge(final_url: current_url) if status == :ok

          current_url = payload
          redirects_left -= 1
        end
      rescue UrlFetchError
        raise
      rescue Timeout::Error
        raise UrlFetchError, "Request exceeded total timeout"
      rescue StandardError => e
        raise UrlFetchError, "Failed to fetch URL: #{e.class}"
      end

      def check_deadline!(deadline)
        remaining = deadline.remaining
        raise UrlFetchError, "Request exceeded total timeout" if remaining <= 0

        remaining
      end

      def parse_and_validate_uri(url)
        uri = URI.parse(url.to_s)
        raise UrlFetchError, "Only HTTPS URLs are permitted" unless uri.is_a?(URI::HTTPS)
        raise UrlFetchError, "URL userinfo is not permitted" if uri.userinfo
        raise UrlFetchError, "URL must include a valid host" if uri.host.nil? || uri.host.empty?
        raise UrlFetchError, "Only port 443 is permitted" unless uri.port == 443

        validate_host!(uri.host)
        uri
      rescue URI::InvalidURIError
        raise UrlFetchError, "Malformed URL"
      end

      def validate_host!(host)
        normalized = host.downcase
        if normalized.end_with?(".")
          log_ssrf_block!("trailing_dot_host", host: normalized)
          raise UrlFetchError, "Trailing-dot hosts are not permitted"
        end

        if blocked_host_literal?(normalized)
          log_ssrf_block!("blocked_host", host: normalized)
          raise UrlFetchError, "Host is not permitted"
        end

        return if @allowed_hosts.empty? || allowed_host?(normalized)

        log_ssrf_block!("host_not_allowlisted", host: normalized)
        raise UrlFetchError, "Host is not in the allowed hosts list"
      end

      def blocked_host_literal?(host)
        return true if host == "localhost" || BLOCKED_HOST_SUFFIXES.any? { |s| host.end_with?(s) }
        return true if host.start_with?("[") || host.include?(":")
        return true if RAW_NUMERIC_HOST_REGEX.match?(host)

        IPAddr.new(host)
        true
      rescue IPAddr::InvalidAddressError
        false
      end

      def allowed_host?(host)
        @allowed_hosts.include?(host)
      end

      def log_ssrf_block!(reason, **context)
        @logger&.warn(event: "ssrf_blocked", message: "ssrf_blocked", reason: reason, **context)
      end

      def resolve_and_validate_ips(host, deadline)
        remaining = check_deadline!(deadline)
        addresses = Timeout.timeout(remaining) { @resolver.getaddresses(host) }
        raise UrlFetchError, "Could not resolve host" if addresses.nil? || addresses.empty?

        normalized_ips = addresses.map do |addr|
          ip = IPAddr.new(addr.to_s)
          ip = ip.native if ip.ipv4_mapped?
          if blocked_ip?(ip)
            log_ssrf_block!("blocked_ip", host: host.downcase)
            raise UrlFetchError, "Resolved IP is in a blocked range"
          end

          ip
        end

        normalized_ips.map(&:to_s)
      end

      def blocked_ip?(ip)
        BLOCKED_CIDRS.any? { |cidr| cidr.include?(ip) }
      end

      # Tries each validated IP with a fresh Net::HTTP (ipaddr is immutable
      # once started). Only pre-yield connect failures retry the next IP;
      # failures after the response block has been entered never do. The
      # scoped Timeout bounds the connect/header phase per attempt against
      # the shared deadline; per-attempt timeouts recompute from remaining.
      # Connecting gets only a share of what remains, so an address that never
      # answers leaves time for the next one.
      def perform_request_with_fallback(uri, pinned_ips, redirects_remaining, profile, deadline)
        pinned_ips.each_with_index do |pinned_ip, idx|
          yielded = { response_block_entered: false }
          last_ip = idx == pinned_ips.length - 1
          begin
            remaining = check_deadline!(deadline)
            http = build_http(uri, pinned_ip, remaining, addresses_left: pinned_ips.length - idx)
            result = Timeout.timeout(remaining) do
              perform_request(http, uri, redirects_remaining, profile, deadline, yielded)
            end
            return result
          rescue Timeout::Error
            raise UrlFetchError, "Request exceeded total timeout" if yielded[:response_block_entered] || last_ip

            next
          rescue *CONNECT_FAILURES
            raise if yielded[:response_block_entered] || last_ip

            next
          end
        end
      end

      # rubocop:disable-next Metrics/ParameterLists
      def perform_request(http, uri, redirects_remaining, profile, deadline, yielded)
        request = Net::HTTP::Get.new(uri.request_uri)
        request["Host"] = uri.host
        request["Accept"] = profile.accept
        request["Accept-Encoding"] = "identity"
        request["User-Agent"] = USER_AGENT

        outcome = nil
        http.start do |conn|
          conn.request(request) do |response|
            yielded[:response_block_entered] = true
            check_deadline!(deadline)
            outcome = handle_response(uri, response, redirects_remaining, profile, deadline)
          end
        end
        outcome
      end

      def build_http(uri, pinned_ip, remaining_time, addresses_left:)
        http = Net::HTTP.new(uri.host, 443)
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        http.min_version = OpenSSL::SSL::TLS1_2_VERSION
        http.ipaddr = pinned_ip
        http.open_timeout = [OPEN_TIMEOUT, remaining_time / addresses_left].min
        http.read_timeout = [READ_TIMEOUT, remaining_time].min
        http.max_retries = 0
        # Otherwise a page that is cut off part-way counts as complete.
        http.ignore_eof = false
        http
      end

      def handle_response(uri, response, redirects_remaining, profile, deadline)
        if response.is_a?(Net::HTTPRedirection)
          raise UrlFetchError, "Too many redirects" if redirects_remaining <= 0

          location = response["Location"]
          raise UrlFetchError, "Redirect missing Location header" if location.nil? || location.empty?

          # Nothing in a redirect's own body is used, so it may be cut off.
          response.ignore_eof = true
          read_bounded_body(response, [profile.max_bytes, MAX_REDIRECT_BODY_BYTES].min, deadline)
          return [:redirect, URI.join(uri.to_s, AddressEscaping.escape_address(location)).to_s]
        end

        raise UrlFetchError, "Unexpected HTTP status #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        mime_type = validate_content_type!(response, profile.content_type_regex, profile.expected_label)
        unpack_compressed_body!(response)
        data = read_bounded_body(response, profile.max_bytes, deadline)
        data = Charset.to_utf8(data, response["Content-Type"]) if profile.transcode_charset
        validate_image_magic!(mime_type, data) if profile.validate_image_magic
        [:ok, { mime_type: mime_type, data: data }]
      end

      def validate_content_type!(response, regex, label)
        content_type = response["Content-Type"].to_s.strip
        match = regex.match(content_type)
        raise UrlFetchError, "Expected #{label} Content-Type" unless match

        match[0].downcase.sub("image/jpg", "image/jpeg")
      end

      # Some servers compress even though the request asks them not to. The size
      # limit counts the unpacked bytes.
      def unpack_compressed_body!(response)
        encoding = response["Content-Encoding"].to_s.strip.downcase
        if COMPRESSION_REGEX.match?(encoding) && !READABLE_COMPRESSION.include?(encoding)
          raise UrlFetchError, "Unsupported Content-Encoding"
        end

        response.decode_content = true
      end

      def validate_image_magic!(mime_type, data)
        validator = IMAGE_MAGIC_VALIDATORS[mime_type]
        return if validator&.call(data)

        raise UrlFetchError, "Image content does not match declared Content-Type"
      end

      def read_bounded_body(response, max_bytes, deadline)
        buffer = String.new(encoding: Encoding::BINARY)
        response.read_body do |chunk|
          check_deadline!(deadline)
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
