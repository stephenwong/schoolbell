# frozen_string_literal: true

require_relative "host_pattern"
require_relative "rate_limiter"

module SchoolBell
  module Security
    class RequestGuard
      ALLOWED_METHODS = %w[GET HEAD POST].freeze
      HOST_PATTERN = HostPattern::HOST_REGEX
      MAX_QUERY_BYTES = 4096
      MAX_PATH_BYTES = 1024
      HEALTHZ_PATH = "/healthz"
      INTERNAL_PROXY_HOSTS = %w[localhost internal].freeze
      CLOUD_RUN_HOST_SUFFIX = ".run.app"

      METHOD_NOT_ALLOWED = [
        405,
        { "content-type" => "text/plain", "allow" => "GET, HEAD, POST" },
        ["Method Not Allowed"]
      ].freeze
      URI_TOO_LONG = [414, { "content-type" => "text/plain" }, ["URI Too Long"]].freeze
      BAD_REQUEST = [400, { "content-type" => "text/plain" }, ["Bad Request"]].freeze
      FORBIDDEN = [403, { "content-type" => "text/plain" }, ["Forbidden"]].freeze

      def initialize(app, allowed_hosts: [], logger: nil, trusted_proxy_cidrs: [])
        @app = app
        @allowed_hosts = Array(allowed_hosts).filter_map { |h| normalize_host(h) }.reject(&:empty?).freeze
        @trusted_networks = RateLimiter.trusted_proxy_networks(trusted_proxy_cidrs)
        @logger = logger
      end

      def call(env)
        method = env["REQUEST_METHOD"].to_s
        path = env["PATH_INFO"].to_s
        query = env["QUERY_STRING"].to_s

        return reject(METHOD_NOT_ALLOWED, "method_not_allowed", method, path) unless ALLOWED_METHODS.include?(method)

        if query.bytesize > MAX_QUERY_BYTES || path.bytesize > MAX_PATH_BYTES
          return reject(URI_TOO_LONG, "uri_too_long", method, path)
        end
        return reject(BAD_REQUEST, "null_byte", method, path) if null_byte?(path) || null_byte?(query)
        return reject(FORBIDDEN, "cross_site_post", method, path) if cross_site_post?(env, method)
        return reject(FORBIDDEN, "invalid_host", method, path) unless host_allowed?(env, path)

        @app.call(env)
      end

      private

      def null_byte?(value)
        value.include?("\0") || value.match?(/%00/i)
      end

      def cross_site_post?(env, method)
        method == "POST" && env["HTTP_SEC_FETCH_SITE"].to_s == "cross-site"
      end

      def host_allowed?(env, path)
        return true if @allowed_hosts.empty? || path == HEALTHZ_PATH

        host = normalize_host(env["HTTP_HOST"])
        return false if host.nil?
        return true if @allowed_hosts.include?(host)
        # A forwarded host is only believed from a shaping proxy: the direct
        # Cloud Run hostname is reachable by anyone, so a caller-supplied
        # X-Forwarded-Host proves nothing without a validated chain (the
        # rightmost forwarded entry, or the peer, in a trusted proxy CIDR).
        return false unless internal_proxy_host?(host) && trusted_chain?(env)

        forwarded = env["HTTP_X_FORWARDED_HOST"].to_s.split(",").last
        forwarded_host = normalize_host(forwarded)
        !forwarded_host.nil? && @allowed_hosts.include?(forwarded_host)
      end

      def trusted_chain?(env)
        entries = env["HTTP_X_FORWARDED_FOR"].to_s.split(",").map(&:strip).reject(&:empty?)
        peer = entries.filter_map { |entry| RateLimiter.parse_ip(entry) }.last ||
               RateLimiter.parse_ip(env["REMOTE_ADDR"])
        !peer.nil? && @trusted_networks.any? { |network| network.include?(peer) }
      end

      def internal_proxy_host?(host)
        INTERNAL_PROXY_HOSTS.include?(host) || host.end_with?(CLOUD_RUN_HOST_SUFFIX)
      end

      def normalize_host(value)
        normalized = value.to_s.strip.sub(/:\d+\z/, "").downcase
        HOST_PATTERN.match?(normalized) ? normalized : nil
      end

      def reject(response, reason, method, path)
        @logger&.warn(
          event: "request_rejected",
          message: "Request rejected by RequestGuard: #{reason}",
          reason: reason,
          method: method,
          path: path[0, 256]
        )
        response
      end
    end
  end
end
