# frozen_string_literal: true

require "date"
require "erb"
require "json"
require "monitor"
require "net/http"
require "openssl"
require "socket"
require "time"
require "timeout"
require "uri"
require_relative "../rest_http_session"
require_relative "../security/safe_log"

# BL-021 Phase 3b (ADR-022): small Net::HTTP client for the Firestore v1
# REST API, duck-compatible with the FakeFirestore seam the stores already
# use (doc get/set-merge/update/delete, where/order_by/limit/start_after,
# plain collection get, buffered transactions). The persisted document
# shapes are unchanged; only the transport changes (no grpc).
module SchoolBell
  module Store
    class FirestoreRestClient # rubocop:disable Metrics/ClassLength
      SCOPES = [
        "https://www.googleapis.com/auth/cloud-platform",
        "https://www.googleapis.com/auth/datastore"
      ].freeze
      OPEN_TIMEOUT = 10
      READ_TIMEOUT = 30
      DEFAULT_PAGE_SIZE = 500
      MAX_TRANSACTION_ATTEMPTS = 5
      # Full-jitter backoff between ABORTED retries: the sleep before
      # attempt n+1 is uniform in [0, BACKOFF_BASE_SECONDS * 2**(n-1)]
      # (caps 20/40/80/160ms). Spreading rival retries out lets hot-document
      # contention (e.g. parallel static-asset rate-limit increments from
      # one IP) clear instead of re-colliding on every immediate retry.
      BACKOFF_BASE_SECONDS = 0.02
      DATABASE_PATH = "/databases/(default)/documents"

      class Error < StandardError
        attr_reader :status_code, :api_status

        def initialize(message = nil, status_code: nil, api_status: nil)
          super(message)
          @status_code = status_code
          @api_status = api_status
        end
      end

      class UnavailableError < Error; end

      TRANSPORT_ERRORS = [
        SocketError, Timeout::Error, EOFError, IOError, Errno::ECONNREFUSED, Errno::ECONNRESET,
        Errno::ECONNABORTED, Errno::ETIMEDOUT, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EPIPE,
        OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError
      ].freeze
      private_constant :TRANSPORT_ERRORS

      Snapshot = Struct.new(:data, :document_id) do
        def exists?
          !data.nil?
        end
      end

      attr_reader :page_size

      def initialize(project_id:, emulator_host: ENV.fetch("FIRESTORE_EMULATOR_HOST", nil),
                     credentials: nil, page_size: DEFAULT_PAGE_SIZE, logger: nil)
        @logger = logger
        @project_id = project_id
        @emulator_host = normalize_emulator_host(emulator_host)
        @credentials = credentials
        @credentials_resolved = !credentials.nil?
        @page_size = Integer(page_size)
        @credentials_monitor = Monitor.new
      end

      def col(name)
        Collection.new(self, name.to_s)
      end

      # Drop this instance's thread-local sessions (test seam; sessions are
      # otherwise dropped automatically on transport errors).
      def clear_sessions!
        RestHttpSession.clear_prefix!("schoolbell_http_firestore_#{object_id}_")
      end

      def self.clear_all_sessions!
        RestHttpSession.clear_prefix!("schoolbell_http_firestore_")
      end

      # Block transactions with client-side write buffering. The block may
      # return a value from its reads (counters, merges); that value is the
      # transaction's return. An ABORTED commit retries the whole block
      # (begin..commit) up to MAX_TRANSACTION_ATTEMPTS times, sleeping a
      # full-jitter exponential backoff between attempts; a block
      # exception rolls back and re-raises unchanged. A transaction that
      # only succeeds after retries logs `firestore_transaction_retried`
      # (attempts + total backoff) so contention stays measurable in prod
      # logs alongside the downstream rate_limit_store_unavailable errors
      # that exhausted retries produce today.
      def transaction
        attempts = 0
        backoff_total = 0.0
        loop do
          attempts += 1
          transaction_id = nil
          commit_attempted = false
          begin
            transaction_id = begin_transaction
            tx = Transaction.new(self, transaction_id)
            result = yield tx
            commit_attempted = true
            commit_transaction(transaction_id, tx.writes)
            log_retried_success(attempts, backoff_total) if attempts > 1
            return result
          rescue Error => e
            rollback_quietly(transaction_id) if transaction_id && !commit_attempted
            raise unless aborted_error?(e) && attempts < MAX_TRANSACTION_ATTEMPTS

            delay = rand * (BACKOFF_BASE_SECONDS * (2**(attempts - 1)))
            backoff_total += delay
            Kernel.sleep(delay)
          rescue StandardError
            rollback_quietly(transaction_id) if transaction_id
            raise
          end
        end
      end

      # --- document operations (used by Document/Transaction) ---------------

      def document_name(relative_path)
        "projects/#{@project_id}#{DATABASE_PATH}/#{relative_path}"
      end

      def get_document(relative_path, transaction: nil)
        return get_document_in_transaction(relative_path, transaction) if transaction

        parsed = perform(:get, document_url(relative_path), nil, nil, retry_on_stale: true)
        Snapshot.new(decode_fields(parsed["fields"] || {}), basename(relative_path))
      rescue Error => e
        raise unless e.status_code == 404

        Snapshot.new(nil, basename(relative_path))
      end

      # Transactional reads go through documents:batchGet: the single-doc
      # GET `?transaction=` form hangs the local emulator (verified), while
      # batchGet with the transaction in the body works on both the
      # emulator and the real API.
      def get_document_in_transaction(relative_path, transaction_id)
        body = { "documents" => [document_name(relative_path)], "transaction" => transaction_id }
        entries = perform(:post, "#{documents_base_url}:batchGet", body, nil, retry_on_stale: true)
        entry = Array(entries).first || {}
        found = entry["found"]
        return Snapshot.new(nil, basename(relative_path)) unless found

        Snapshot.new(decode_fields(found["fields"] || {}), basename(relative_path))
      end

      def write_document(name, attrs, merge:)
        query = merge ? attrs.keys.map { |k| ["updateMask.fieldPaths", k.to_s] } : nil
        perform(:patch, document_url_by_name(name), { "fields" => encode_fields(attrs) }, query,
                retry_on_stale: true)
        nil
      end

      def update_document(name, attrs)
        write = update_write(name, attrs, precondition: true)
        perform(:post, "#{documents_base_url}:commit", { "writes" => [write] })
        nil
      end

      def delete_document(name)
        perform(:delete, document_url_by_name(name), nil, nil, retry_on_stale: true)
        nil
      rescue Error => e
        raise unless e.status_code == 404

        nil
      end

      def update_write(name, attrs, precondition: false)
        write = { "update" => { "name" => name, "fields" => encode_fields(attrs) } }
        write["updateMask"] = { "fieldPaths" => attrs.keys.map(&:to_s) }
        write["currentDocument"] = { "exists" => true } if precondition
        write
      end

      def set_write(name, attrs, merge:)
        return update_write(name, attrs) if merge

        { "update" => { "name" => name, "fields" => encode_fields(attrs) } }
      end

      # --- queries -----------------------------------------------------------

      def run_query(collection_name, filters:, order_field:, limit_count:, start_after:)
        if limit_count
          return run_query_once(collection_name, filters: filters, order_field: order_field,
                                                 limit_count: limit_count, start_after: start_after)
        end

        paginate_query(collection_name, filters: filters, order_field: order_field, start_after: start_after)
      end

      # --- transactions ------------------------------------------------------

      def begin_transaction
        perform(:post, "#{documents_base_url}:beginTransaction", {}, nil, retry_on_stale: true)["transaction"]
      end

      def commit_transaction(transaction_id, writes)
        perform(:post, "#{documents_base_url}:commit", { "transaction" => transaction_id, "writes" => writes })
      end

      def rollback_transaction(transaction_id)
        perform(:post, "#{documents_base_url}:rollback", { "transaction" => transaction_id })
      end

      # --- value codec -------------------------------------------------------

      def encode_fields(attrs)
        attrs.to_h { |key, value| [key.to_s, encode_value(value)] }
      end

      def decode_fields(fields)
        fields.to_h { |key, value| [key.to_sym, decode_value(value)] }
      end

      def encode_value(value)
        case value
        when nil then { "nullValue" => nil }
        when true, false then { "booleanValue" => value }
        when Integer then { "integerValue" => value.to_s }
        when Float then { "doubleValue" => value }
        when Time then { "timestampValue" => format_timestamp(value) }
        when DateTime then { "timestampValue" => format_timestamp(value.to_time) }
        when Array then encode_array(value)
        when Hash then { "mapValue" => { "fields" => encode_fields(value) } }
        else { "stringValue" => value.to_s }
        end
      end

      def decode_value(value)
        return nil unless value.is_a?(Hash)

        key, raw = value.first
        case key
        when "nullValue" then nil
        when "booleanValue", "stringValue" then raw
        when "integerValue" then Integer(raw.to_s)
        when "doubleValue" then decode_double(raw)
        when "timestampValue" then Time.parse(raw.to_s)
        when "arrayValue" then Array(raw["values"]).map { |v| decode_value(v) }
        when "mapValue" then decode_fields(raw["fields"] || {})
        end
      end

      # --- plumbing ----------------------------------------------------------

      private

      class Collection
        def initialize(client, name, state = {})
          @client = client
          @name = name
          @filters = state.fetch(:filters, [])
          @limit_count = state[:limit_count]
          @order_field = state[:order_field]
          @start_after_value = state[:start_after_value]
        end

        def doc(id)
          Document.new(@client, @name, id.to_s)
        end

        def where(field, operator, value)
          raise ArgumentError, "Unsupported where operator: #{operator.inspect}" unless [:==, "=="].include?(operator)

          spawn(filters: @filters + [[field.to_s, value]])
        end

        def order_by(field, direction = nil)
          if direction && !direction.to_s.downcase.start_with?("a")
            raise ArgumentError, "Unsupported order_by direction: #{direction.inspect}"
          end

          spawn(order_field: field.to_s)
        end

        def limit(count)
          spawn(limit_count: Integer(count))
        end

        def start_after(value)
          spawn(start_after_value: value)
        end

        def get
          @client.run_query(@name, filters: @filters, order_field: @order_field,
                                   limit_count: @limit_count, start_after: @start_after_value)
        end

        private

        def spawn(**updates)
          state = { filters: @filters, limit_count: @limit_count, order_field: @order_field,
                    start_after_value: @start_after_value }.merge(updates)
          self.class.new(@client, @name, state)
        end
      end

      class Document
        attr_reader :collection_name, :document_id

        def initialize(client, collection_name, document_id)
          @client = client
          @collection_name = collection_name
          @document_id = document_id
        end

        def relative_path
          "#{@collection_name}/#{@document_id}"
        end

        def name
          @client.document_name(relative_path)
        end

        def get
          @client.get_document(relative_path)
        end

        def set(attrs, merge: false)
          @client.write_document(name, attrs, merge: merge)
        end

        def update(attrs)
          @client.update_document(name, attrs)
        end

        def delete
          @client.delete_document(name)
        end
      end

      class Transaction
        attr_reader :writes

        def initialize(client, transaction_id)
          @client = client
          @transaction_id = transaction_id
          @writes = []
          @buffered = {}
        end

        def get(doc_ref)
          snapshot = @client.get_document(doc_ref.relative_path, transaction: @transaction_id)
          apply_buffered(doc_ref.name, snapshot)
        end

        def set(doc_ref, attrs, merge: false)
          buffer_set(doc_ref.name, attrs, merge: merge)
          @writes << @client.set_write(doc_ref.name, attrs, merge: merge)
          nil
        end

        def update(doc_ref, attrs)
          buffer_set(doc_ref.name, attrs, merge: true)
          @writes << @client.update_write(doc_ref.name, attrs, precondition: true)
          nil
        end

        def delete(doc_ref)
          @buffered[doc_ref.name] = :deleted
          @writes << { "delete" => doc_ref.name }
          nil
        end

        private

        def buffer_set(name, attrs, merge:)
          normalized = attrs.to_h { |k, v| [k.to_sym, v] }
          @buffered[name] = next_buffered(@buffered[name], normalized, merge)
        end

        # Delete-then-merge-set resurrects attrs-only, matching
        # FakeFirestore (delete removes the document before the
        # merge-set creates it again).
        def next_buffered(current, normalized, merge)
          return normalized if !merge || current == :deleted
          return current.merge(normalized) if current.is_a?(Hash)
          return [:merge, current.last.merge(normalized)] if current.is_a?(Array) && current.first == :merge

          [:merge, normalized]
        end

        def apply_buffered(name, snapshot)
          buffered = @buffered[name]
          return snapshot if buffered.nil?
          return Snapshot.new(nil, snapshot.document_id) if buffered == :deleted
          return Snapshot.new(buffered.dup, snapshot.document_id) if buffered.is_a?(Hash)
          return snapshot unless buffered.is_a?(Array) && buffered.first == :merge

          data = snapshot.exists? ? snapshot.data.merge(buffered.last) : buffered.last.dup
          Snapshot.new(data, snapshot.document_id)
        end
      end

      def paginate_query(collection_name, filters:, order_field:, start_after:)
        results = []
        cursor = start_after
        loop do
          page = run_query_once(collection_name, filters: filters, order_field: order_field || "__name__",
                                                 limit_count: @page_size, start_after: cursor)
          results.concat(page)
          break if page.length < @page_size

          cursor = page.last.document_id
        end
        results
      end

      def run_query_once(collection_name, filters:, order_field:, limit_count:, start_after:)
        body = { "structuredQuery" => structured_query(collection_name, filters, order_field, limit_count,
                                                       start_after) }
        entries = perform(:post, "#{documents_base_url}:runQuery", body, nil, retry_on_stale: true)
        Array(entries).filter_map do |entry|
          document = entry["document"]
          next unless document

          Snapshot.new(decode_fields(document["fields"] || {}), basename(document["name"].to_s))
        end
      end

      def structured_query(collection_name, filters, order_field, limit_count, start_after)
        query = { "from" => [{ "collectionId" => collection_name }] }
        query["where"] = where_filter(filters) unless filters.empty?
        query["orderBy"] = [{ "field" => { "fieldPath" => order_field }, "direction" => "ASCENDING" }] if order_field
        query["limit"] = Integer(limit_count) if limit_count
        query["startAt"] = cursor_for(collection_name, start_after) if start_after
        query
      end

      def where_filter(filters)
        encoded = filters.map do |field, value|
          { "fieldFilter" => { "field" => { "fieldPath" => field }, "op" => "EQUAL", "value" => encode_value(value) } }
        end
        return encoded.first if encoded.length == 1

        { "compositeFilter" => { "op" => "AND", "filters" => encoded } }
      end

      def cursor_for(collection_name, start_after)
        id = start_after.respond_to?(:document_id) ? start_after.document_id : start_after.to_s
        { "values" => [{ "referenceValue" => document_name("#{collection_name}/#{id}") }], "before" => false }
      end

      def encode_array(values)
        return { "arrayValue" => {} } if values.empty?

        { "arrayValue" => { "values" => values.map { |v| encode_value(v) } } }
      end

      def decode_double(value)
        return value.to_f if value.is_a?(Numeric)

        Float(value.to_s)
      rescue ArgumentError, TypeError
        nil
      end

      def format_timestamp(time)
        utc = time.getutc
        base = utc.strftime("%Y-%m-%dT%H:%M:%S")
        fraction = format("%09d", utc.nsec).sub(/0+\z/, "")
        fraction.empty? ? "#{base}Z" : "#{base}.#{fraction}Z"
      end

      def rollback_quietly(transaction_id)
        rollback_transaction(transaction_id)
      rescue StandardError
        nil
      end

      def aborted_error?(error)
        error.status_code == 409 || error.api_status == "ABORTED"
      end

      def log_retried_success(attempts, backoff_total)
        Security::SafeLog.info(
          @logger, event: "firestore_transaction_retried",
                   message: "Firestore transaction succeeded after ABORTED retries",
                   attempts: attempts, backoff_ms: (backoff_total * 1000).round
        )
      end

      def basename(relative_path)
        relative_path.to_s.split("/").last
      end

      def normalize_emulator_host(host)
        value = host.to_s.strip.sub(%r{/+\z}, "")
        return nil if value.empty?
        return value if value.start_with?("http://", "https://")

        "http://#{value}"
      end

      def documents_base_url
        return "#{@emulator_host}/v1/projects/#{@project_id}#{DATABASE_PATH}" if @emulator_host

        "https://firestore.googleapis.com/v1/projects/#{@project_id}#{DATABASE_PATH}"
      end

      def document_url(relative_path)
        "#{documents_base_url}/#{relative_path.split("/").map { |seg| ERB::Util.url_encode(seg) }.join("/")}"
      end

      def document_url_by_name(name)
        prefix = "projects/#{@project_id}#{DATABASE_PATH}/"
        document_url(name.delete_prefix(prefix))
      end

      def perform(method, url, body = nil, query = nil, retry_on_stale: false)
        uri = URI(url)
        uri.query = URI.encode_www_form(query) if query && !query.empty?
        response = RestHttpSession.perform(
          { key: session_key(uri), host: uri.host, port: uri.port, use_ssl: uri.scheme == "https",
            open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT },
          retry_on_stale: retry_on_stale, transport_errors: TRANSPORT_ERRORS
        ) do |http|
          http.request(build_request(method, uri, body))
        end
        status = response.code.to_i
        return parse_body(response.body) if (200..299).cover?(status)

        raise_http_error(status, response.body)
      rescue Error
        raise
      rescue *TRANSPORT_ERRORS => e
        raise Error.new("Firestore transport failure: #{e.class}", status_code: nil)
      end

      def session_key(uri)
        "schoolbell_http_firestore_#{object_id}_#{uri.scheme}://#{uri.host}:#{uri.port}"
      end

      def raise_http_error(status, body)
        api_status = extract_api_status(body)
        message = "Firestore request failed (#{status})"
        if status == 503 || api_status == "UNAVAILABLE"
          raise UnavailableError.new(message, status_code: status, api_status: api_status)
        end

        raise Error.new(message, status_code: status, api_status: api_status)
      end

      def extract_api_status(body)
        parsed = JSON.parse(body.to_s)
        parsed.dig("error", "status")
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
