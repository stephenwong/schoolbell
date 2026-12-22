# frozen_string_literal: true

require "faraday"
require "net/http"
require "openssl"
require "socket"
require "timeout"
require "uri"
require_relative "../rest_http_session"

# BL-022 Gate 2: persistent-transport replacement for the Faraday object
# shared by GoogleOAuth and IdTokenVerifier. Faraday's net_http adapter
# opens and closes a fresh Net::HTTP connection per request with no pooling
# hook; this transport reuses thread-local sessions (RestHttpSession) behind
# the same get/post surface returning `status`/`body`, and maps transport
# failures onto the Faraday error classes callers already rescue
# (`Faraday::TimeoutError` for timeouts, `Faraday::ConnectionFailed` for
# connection failures — both `Faraday::Error` subclasses). Token POSTs are
# writes and are never auto-retried; JWKS GETs retry once on stale sessions.
module SchoolBell
  module Auth
    class PersistentHttpTransport
      Response = Struct.new(:status, :body)

      TRANSPORT_ERRORS = [
        SocketError, Timeout::Error, EOFError, IOError, Errno::ECONNREFUSED, Errno::ECONNRESET,
        Errno::ECONNABORTED, Errno::ETIMEDOUT, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EPIPE,
        OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError
      ].freeze
      private_constant :TRANSPORT_ERRORS

      def self.clear_sessions!
        RestHttpSession.clear_prefix!("schoolbell_http_oauth_")
      end

      def initialize(open_timeout: 10, read_timeout: 10)
        @open_timeout = open_timeout
        @read_timeout = read_timeout
      end

      def get(url)
        perform(:get, url, nil, {})
      end

      def post(url, body, headers = {})
        perform(:post, url, body, headers)
      end

      private

      def perform(method, url, body, headers)
        uri = URI(url)
        response = RestHttpSession.perform(
          { key: session_key(uri), host: uri.host, port: uri.port, use_ssl: uri.scheme == "https",
            open_timeout: @open_timeout, read_timeout: @read_timeout },
          retry_on_stale: method == :get, transport_errors: TRANSPORT_ERRORS
        ) do |http|
          http.request(build_request(method, uri, body, headers))
        end
        Response.new(response.code.to_i, response.body.to_s)
      rescue Timeout::Error, Errno::ETIMEDOUT => e
        raise Faraday::TimeoutError, e.message
      rescue OpenSSL::SSL::SSLError => e
        raise Faraday::SSLError, e.message
      rescue *TRANSPORT_ERRORS => e
        raise Faraday::ConnectionFailed, e.message
      end

      def build_request(method, uri, body, headers)
        request = method == :get ? Net::HTTP::Get.new(uri, headers) : Net::HTTP::Post.new(uri, headers)
        request.body = body unless body.nil?
        request
      end

      def session_key(uri)
        "schoolbell_http_oauth_#{uri.scheme}://#{uri.host}:#{uri.port}"
      end
    end
  end
end
