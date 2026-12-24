# frozen_string_literal: true

require "erb"
require "monitor"
require "net/http"
require "openssl"
require "socket"
require "timeout"
require_relative "../rest_http_session"
require_relative "../security/safe_log"
require_relative "firestore_rest_client/queries"
require_relative "firestore_rest_client/references"
require_relative "firestore_rest_client/transport"
require_relative "firestore_rest_client/value_codec"

# BL-021 Phase 3b (ADR-022): small Net::HTTP client for the Firestore v1
# REST API, duck-compatible with the FakeFirestore seam the stores already
# use (doc get/set-merge/update/delete, where/order_by/limit/start_after,
# plain collection get, buffered transactions). The persisted document
# shapes are unchanged; only the transport changes (no grpc).
module SchoolBell
  module Store
    class FirestoreRestClient
      include Queries
      include Transport
      include ValueCodec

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
      # contention (e.g. parallel rate-limit increments from one IP) clear
      # instead of re-colliding on every immediate retry.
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

      Snapshot = Struct.new(:data, :document_id) do
        def exists?
          !data.nil?
        end
      end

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
            # Firestore keeps the documents locked for up to a minute after a
            # commit that never arrived. Only an aborted commit has let go of them.
            rollback_quietly(transaction_id) if transaction_id && !(commit_attempted && aborted_error?(e))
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
        entry = perform_streamed("#{documents_base_url}:batchGet", body).first || {}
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

      private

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
    end
  end
end
