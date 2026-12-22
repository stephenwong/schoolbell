# frozen_string_literal: true

require "erb"
require "json"
require "net/http"
require "openssl"
require "socket"
require "timeout"
require "uri"
require_relative "../rest_http_session"

# BL-021 Phase 3a: small Net::HTTP client for the Google Calendar v3 REST
# API, replacing the generated google-apis-calendar_v3 client (ADR-022).
# Events are plain camelCase hashes in/out; HTTP failures raise Error
# carrying the numeric status_code (nil for transport failures), and inserts
# are never retried automatically.
module SchoolBell
  module Calendar
    class CalendarClient
      BASE_URL = "https://www.googleapis.com/calendar/v3"
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 30

      class Error < StandardError
        attr_reader :status_code

        def initialize(message = nil, status_code: nil)
          super(message)
          @status_code = status_code
        end
      end

      TRANSPORT_ERRORS = [
        SocketError, Timeout::Error, EOFError, IOError, Errno::ECONNREFUSED, Errno::ECONNRESET,
        Errno::ECONNABORTED, Errno::ETIMEDOUT, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EPIPE,
        OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError
      ].freeze
      private_constant :TRANSPORT_ERRORS

      QUERY_PARAM_NAMES = {
        private_extended_property: "privateExtendedProperty",
        time_min: "timeMin",
        time_max: "timeMax",
        time_zone: "timeZone",
        max_results: "maxResults",
        page_token: "pageToken"
      }.freeze
      private_constant :QUERY_PARAM_NAMES

      def initialize(access_token:)
        @access_token = access_token
      end

      # Sessions are shared across token-bound instances (Authorization is
      # set per request, never on the session), so clearing is class-level.
      def self.clear_sessions!
        RestHttpSession.clear_prefix!("schoolbell_http_calendar_")
      end

      def insert_event(calendar_id, event)
        # Never retried: an ambiguous insert failure could duplicate the event.
        perform(:post, events_path(calendar_id), event, retry_on_stale: false)
      end

      def patch_event(calendar_id, event_id, event)
        perform(:patch, events_path(calendar_id, event_id), event, retry_on_stale: true)
      end

      def list_events(calendar_id, **params)
        query = {}
        params.each do |key, value|
          name = QUERY_PARAM_NAMES.fetch(key) { raise ArgumentError, "unknown list_events param: #{key}" }
          query[name] = value unless value.nil?
        end
        perform(:get, events_path(calendar_id), nil, query: query, retry_on_stale: true)
      end

      private

      def session_key(uri)
        "schoolbell_http_calendar_#{uri.scheme}://#{uri.host}:#{uri.port}"
      end

      def events_path(calendar_id, event_id = nil)
        path = "/calendars/#{ERB::Util.url_encode(calendar_id.to_s)}/events"
        event_id ? "#{path}/#{ERB::Util.url_encode(event_id.to_s)}" : path
      end

      def perform(method, path, body, query: nil, retry_on_stale: false)
        uri = URI("#{BASE_URL}#{path}")
        uri.query = URI.encode_www_form(query) unless query.nil? || query.empty?
        response = RestHttpSession.perform(
          { key: session_key(uri), host: uri.host, port: uri.port, use_ssl: uri.scheme == "https",
            open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT },
          retry_on_stale: retry_on_stale, transport_errors: TRANSPORT_ERRORS
        ) do |http|
          http.request(build_request(method, uri, body))
        end
        status = response.code.to_i
        unless (200..299).cover?(status)
          raise Error.new("Google Calendar request failed (#{status})", status_code: status)
        end

        parse_body(response.body)
      rescue Error
        raise
      rescue *TRANSPORT_ERRORS => e
        raise Error.new("Google Calendar transport failure: #{e.class}", status_code: nil)
      end

      def build_request(method, uri, body)
        request = case method
                  when :get then Net::HTTP::Get.new(uri)
                  when :post then Net::HTTP::Post.new(uri)
                  when :patch then Net::HTTP::Patch.new(uri)
                  else raise ArgumentError, "unsupported method: #{method}"
                  end
        request["Authorization"] = "Bearer #{@access_token}"
        unless body.nil?
          request["Content-Type"] = "application/json"
          request.body = JSON.generate(body)
        end
        request
      end

      def parse_body(body)
        text = body.to_s
        return {} if text.strip.empty?

        parsed = JSON.parse(text)
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        raise Error.new("Google Calendar returned invalid JSON", status_code: nil)
      end
    end
  end
end
