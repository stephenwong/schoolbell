# frozen_string_literal: true

require "json"
require "net/http"
require "uri"
require_relative "../../rest_http_session"

module SchoolBell
  module Store
    class FirestoreRestClient
      module Transport
        private

        def perform(method, url, body = nil, query = nil, retry_on_stale: false)
          uri = URI(url)
          uri.query = URI.encode_www_form(query) if query && !query.empty?
          response = RestHttpSession.perform(
            { key: session_key(uri), host: uri.host, port: uri.port, use_ssl: uri.scheme == "https",
              open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT },
            retry_on_stale: retry_on_stale
          ) do |http|
            http.request(build_request(method, uri, body))
          end
          status = response.code.to_i
          return parse_body(response.body) if (200..299).cover?(status)

          raise_api_error(status, extract_api_status(response.body))
        rescue Error
          raise
        rescue *RestHttpSession::TRANSPORT_ERRORS => e
          raise Error.new("Firestore transport failure: #{e.class}", status_code: nil)
        end

        def session_key(uri)
          "schoolbell_http_firestore_#{object_id}_#{uri.scheme}://#{uri.host}:#{uri.port}"
        end

        # runQuery and batchGet stream an array, so an error can arrive as an
        # entry of a successful answer.
        def perform_streamed(url, body)
          entries = Array(perform(:post, url, body, nil, retry_on_stale: true))
          error = entries.filter_map { |entry| entry["error"] }.first
          raise_api_error(error["code"], error["status"]) if error
          entries
        end

        def raise_api_error(status, api_status)
          message = "Firestore request failed (#{status})"
          if status == 503 || api_status == "UNAVAILABLE"
            raise UnavailableError.new(message, status_code: status, api_status: api_status)
          end

          raise Error.new(message, status_code: status, api_status: api_status)
        end

        def extract_api_status(body)
          parsed = JSON.parse(body.to_s)
          parsed = parsed.first if parsed.is_a?(Array)
          error = parsed["error"] if parsed.is_a?(Hash)
          error["status"] if error.is_a?(Hash)
        rescue JSON::ParserError
          nil
        end

        def parse_body(body)
          text = body.to_s
          return {} if text.strip.empty?

          JSON.parse(text)
        rescue JSON::ParserError
          raise Error.new("Firestore returned invalid JSON", status_code: nil)
        end

        def build_request(method, uri, body)
          headers = {}
          headers["Content-Type"] = "application/json" unless body.nil?
          apply_credentials(headers) unless @emulator_host
          request = case method
                    when :get then Net::HTTP::Get.new(uri, headers)
                    when :post then Net::HTTP::Post.new(uri, headers)
                    when :patch then Net::HTTP::Patch.new(uri, headers)
                    when :delete then Net::HTTP::Delete.new(uri, headers)
                    else raise ArgumentError, "unsupported method: #{method}"
                    end
          request.body = JSON.generate(body) unless body.nil?
          request
        end

        def apply_credentials(headers)
          credentials = resolved_credentials
          if credentials.respond_to?(:apply!)
            credentials.apply!(headers)
          elsif credentials.respond_to?(:fetch_access_token)
            token = credentials.fetch_access_token
            headers["Authorization"] = "Bearer #{token.is_a?(Hash) ? token["access_token"] : token}"
          end
        rescue Error
          raise
        rescue StandardError => e
          raise Error.new("Failed to apply Google Cloud credentials: #{e.class}", status_code: nil)
        end

        def resolved_credentials
          return @credentials if @credentials_resolved

          @credentials_monitor.synchronize do
            unless @credentials_resolved
              @credentials = build_default_credentials
              @credentials_resolved = true
            end
            @credentials
          end
        end

        def build_default_credentials
          require "googleauth"
          Google::Auth.get_application_default(SCOPES)
        rescue StandardError => e
          raise Error.new("Failed to resolve Google Cloud credentials: #{e.class}", status_code: nil)
        end
      end
    end
  end
end
