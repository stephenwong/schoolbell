# frozen_string_literal: true

require "net/http"
require "openssl"
require "socket"
require "timeout"

# Thread-local persistent Net::HTTP sessions for the REST clients (BL-022
# Gate 1). Sessions are created lazily on first use per thread (boot stays
# connection-free), carry explicit timeouts with net-http's own retry
# disabled (`max_retries: 0` — retry policy lives here, per call site), and
# are dropped on any transport error so the next request starts fresh.
# Callers classify each operation: `retry_on_stale: true` re-sends once on a
# fresh session after a stale-connection failure (reads and absolute-value
# writes only); ambiguous writes (Calendar inserts, Firestore commits)
# pass false and surface the failure instead of risking duplicates.
#
# Session options hash: {key:, host:, port:, use_ssl:, open_timeout:, read_timeout:}
module SchoolBell
  module RestHttpSession
    KEEP_ALIVE_TIMEOUT = 30
    TRANSPORT_ERRORS = [
      SocketError, Timeout::Error, EOFError, IOError, Errno::ECONNREFUSED, Errno::ECONNRESET,
      Errno::ECONNABORTED, Errno::ETIMEDOUT, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EPIPE,
      OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError
    ].freeze

    class << self
      def session_for(options)
        Thread.current[options[:key]] ||= Net::HTTP.start(
          options[:host], options[:port], use_ssl: options[:use_ssl],
                                          open_timeout: options[:open_timeout], read_timeout: options[:read_timeout],
                                          max_retries: 0, keep_alive_timeout: KEEP_ALIVE_TIMEOUT
        )
      end

      def perform(options, retry_on_stale:)
        attempts = 0
        begin
          attempts += 1
          yield session_for(options)
        rescue *TRANSPORT_ERRORS
          drop(options[:key])
          retry if retry_on_stale && attempts < 2

          raise
        end
      end

      def drop(key)
        http = Thread.current[key]
        Thread.current[key] = nil
        finish_quietly(http) if http
      end

      def clear_prefix!(prefix)
        Thread.current.keys.select { |key| key.to_s.start_with?(prefix) }.each { |key| drop(key) }
      end

      private

      def finish_quietly(http)
        http.finish if http.respond_to?(:started?) && http.started?
      rescue StandardError
        nil
      end
    end
  end
end
