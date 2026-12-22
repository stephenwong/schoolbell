# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"
require "stringio"
require "tmpdir"
require_relative "../../lib/store/firestore_rest_client"

# Fake googleauth-style credentials: apply! puts a bearer header on the
# request headers hash, mirroring Signet credentials.
class FakeCredentials
  attr_reader :apply_count, :last_token

  def initialize
    @apply_count = 0
    @sequence = 0
  end

  def apply!(headers)
    @apply_count += 1
    @sequence += 1
    @last_token = "token-#{@sequence}"
    headers["Authorization"] = "Bearer #{@last_token}"
  end
end

RSpec.describe SchoolBell::Store::FirestoreRestClient do
  subject(:client) do
    described_class.new(project_id: "test-project", credentials: credentials)
  end

  let(:credentials) { FakeCredentials.new }
  let(:base) { "https://firestore.googleapis.com/v1/projects/test-project/databases/(default)/documents" }
  let(:doc_url) { "#{base}/notices/fp1" }
  let(:doc_name) { "projects/test-project/databases/(default)/documents/notices/fp1" }

  def collection(name) = client.col(name)

  describe "value codec (exact wire assertions)" do
    it "encodes nil as explicit nullValue, integers as strings, floats, booleans, timestamps, empty arrays and maps" do
      captured = nil
      stub_request(:patch, doc_url).with do |req|
        captured = JSON.parse(req.body)
        true
      end
                                   .to_return(status: 200, body: "{}")

      collection("notices").doc("fp1").set(
        {
          nothing: nil, flag: true, count: 42, confidence: 0.9, title: "Assembly",
          expires_at: Time.utc(2027, 1, 2, 3, 4, 5), empty_list: [], year_groups: ["Year 3"],
          children: [{ name: "Mia", year_group: "Year 3" }]
        }
      )

      expect(captured["fields"]).to eq(
        "nothing" => { "nullValue" => nil },
        "flag" => { "booleanValue" => true },
        "count" => { "integerValue" => "42" },
        "confidence" => { "doubleValue" => 0.9 },
        "title" => { "stringValue" => "Assembly" },
        "expires_at" => { "timestampValue" => "2027-01-02T03:04:05Z" },
        "empty_list" => { "arrayValue" => {} },
        "year_groups" => { "arrayValue" => { "values" => [{ "stringValue" => "Year 3" }] } },
        "children" => {
          "arrayValue" => {
            "values" => [{
              "mapValue" => {
                "fields" => {
                  "name" => { "stringValue" => "Mia" },
                  "year_group" => { "stringValue" => "Year 3" }
                }
              }
            }]
          }
        }
      )
    end

    it "decodes read-back types: Time, Float, Integer, empty array key-present, explicit null key-present" do
      body = {
        "name" => doc_name,
        "fields" => {
          "parse_at" => { "timestampValue" => "2026-10-12T01:02:03Z" },
          "confidence" => { "doubleValue" => 0.75 },
          "count" => { "integerValue" => "7" },
          "nothing" => { "nullValue" => nil },
          "empty_list" => { "arrayValue" => {} },
          "children" => {
            "arrayValue" => {
              "values" => [{ "mapValue" => { "fields" => { "name" => { "stringValue" => "Mia" } } } }]
            }
          }
        }
      }
      stub_request(:get, doc_url).to_return(status: 200, body: body.to_json)

      snap = collection("notices").doc("fp1").get

      expect(snap.exists?).to be(true)
      expect(snap.document_id).to eq("fp1")
      expect(snap.data[:parse_at]).to eq(Time.utc(2026, 10, 12, 1, 2, 3))
      expect(snap.data[:confidence]).to eq(0.75)
      expect(snap.data[:count]).to eq(7)
      expect(snap.data.key?(:nothing)).to be(true)
      expect(snap.data[:nothing]).to be_nil
      expect(snap.data[:empty_list]).to eq([])
      expect(snap.data[:children]).to eq([{ name: "Mia" }])
    end

    it "reads a missing document as a non-existent snapshot" do
      stub_request(:get, doc_url).to_return(status: 404, body: { "error" => { "status" => "NOT_FOUND" } }.to_json)

      snap = collection("notices").doc("fp1").get

      expect(snap.exists?).to be(false)
      expect(snap.data).to be_nil
    end

    it "encodes a nil expires_at as explicit timestamp-free null for calendar-linked docs" do
      captured = nil
      stub_request(:patch, doc_url).with do |req|
        captured = JSON.parse(req.body)
        true
      end
                                   .to_return(status: 200, body: "{}")

      collection("notices").doc("fp1").set({ expires_at: nil })

      expect(captured["fields"]["expires_at"]).to eq({ "nullValue" => nil })
    end
  end

  describe "writes" do
    it "merge set uses updateMask with each top-level field path" do
      # Captured via a Net::HTTP.start stub rather than WebMock: WebMock's
      # Addressable URI normalization collapses duplicate query keys.
      captured_request = nil
      http = instance_double(Net::HTTP)
      allow(http).to receive(:request) do |request|
        captured_request = request
        instance_double(Net::HTTPResponse, code: "200", body: "{}")
      end
      allow(Net::HTTP).to receive(:start).and_return(http)

      collection("notices").doc("fp1").set({ status: "merged", merged_into: nil }, merge: true)

      expect(URI.decode_www_form(captured_request.uri.query))
        .to match_array([["updateMask.fieldPaths", "status"], ["updateMask.fieldPaths", "merged_into"]])
    end

    it "update sends an exists precondition and raises when the document is missing" do
      stub_request(:post, "#{base}:commit")
        .with { |req| JSON.parse(req.body).dig("writes", 0, "currentDocument", "exists") == true }
        .to_return(status: 400, body: { "error" => { "status" => "FAILED_PRECONDITION" } }.to_json)

      expect { collection("notices").doc("fp1").update({ status: "skipped" }) }
        .to raise_error(described_class::Error)
    end

    it "delete issues DELETE and treats 404 as success" do
      stub_request(:delete, doc_url).to_return(status: 404, body: "{}")

      expect { collection("notices").doc("fp1").delete }.not_to raise_error
    end
  end

  describe "queries" do
    it "translates where/order_by/limit/start_after into a structuredQuery" do
      captured = nil
      stub_request(:post, "#{base}:runQuery").with do |req|
        captured = JSON.parse(req.body)
        true
      end
                                             .to_return(status: 200, body: "[]")

      collection("notices").where(:status, :==, "skipped").order_by(:__name__).limit(2).start_after("fp1").get

      query = captured["structuredQuery"]
      expect(query["from"]).to eq([{ "collectionId" => "notices" }])
      expect(query["where"]["fieldFilter"]).to eq(
        "field" => { "fieldPath" => "status" }, "op" => "EQUAL", "value" => { "stringValue" => "skipped" }
      )
      expect(query["orderBy"]).to eq([{ "field" => { "fieldPath" => "__name__" }, "direction" => "ASCENDING" }])
      expect(query["limit"]).to eq(2)
      expect(query["startAt"]).to eq(
        "values" => [{ "referenceValue" => doc_name }], "before" => false
      )
    end

    it "decodes query results into snapshots in document order" do
      body = [
        { "document" => { "name" => doc_name, "fields" => { "title" => { "stringValue" => "A" } } } },
        { "document" => { "name" => "#{base}/notices/fp2", "fields" => { "title" => { "stringValue" => "B" } } } }
      ]
      stub_request(:post, "#{base}:runQuery").to_return(status: 200, body: body.to_json)

      snaps = collection("notices").get

      expect(snaps.map(&:document_id)).to eq(%w[fp1 fp2])
      expect(snaps.map { |s| s.data[:title] }).to eq(%w[A B])
    end

    it "paginates plain collection gets with startAt cursors" do
      paging_client = described_class.new(project_id: "test-project", credentials: credentials, page_size: 2)
      bodies = []
      stub_request(:post, "#{base}:runQuery").to_return do |req|
        bodies << JSON.parse(req.body)
        page =
          if bodies.length == 1
            (1..2).map { |i| { "document" => { "name" => "#{base}/notices/fp#{i}", "fields" => {} } } }
          else
            [{ "document" => { "name" => "#{base}/notices/fp3", "fields" => {} } }]
          end
        { status: 200, body: page.to_json }
      end

      snaps = paging_client.col("notices").get

      expect(snaps.map(&:document_id)).to eq(%w[fp1 fp2 fp3])
      expect(bodies.length).to eq(2)
      expect(bodies.first["structuredQuery"]["limit"]).to eq(2)
      expect(bodies.first["structuredQuery"]).not_to have_key("startAt")
      expect(bodies[1]["structuredQuery"]["startAt"]["values"].first["referenceValue"])
        .to end_with("/notices/fp2")
    end
  end

  describe "transactions" do
    let(:begin_url) { "#{base}:beginTransaction" }
    let(:commit_url) { "#{base}:commit" }
    let(:rollback_url) { "#{base}:rollback" }

    it "buffers writes and commits them with updateMask; reads inside see buffered writes" do
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, "#{base}:batchGet")
        .with(body: { "documents" => [doc_name], "transaction" => "tx-1" }.to_json)
        .to_return(
          status: 200,
          body: [{ "found" => { "name" => doc_name,
                                "fields" => { "status" => { "stringValue" => "pending" } } } }].to_json
        )
      commit_body = nil
      stub_request(:post, commit_url).with do |req|
        commit_body = JSON.parse(req.body)
        true
      end
                                     .to_return(status: 200, body: "{}")

      result = client.transaction do |tx|
        ref = collection("notices").doc("fp1")
        tx.set(ref, { status: "approved" }, merge: true)
        snap = tx.get(ref)
        snap.data[:status]
      end

      expect(result).to eq("approved")
      expect(commit_body["transaction"]).to eq("tx-1")
      write = commit_body["writes"].first
      expect(write["currentDocument"]).to be_nil
      expect(write["updateMask"]["fieldPaths"]).to eq(["status"])
      expect(write["update"]["fields"]["status"]).to eq({ "stringValue" => "approved" })
    end

    it "tx.update commits with an exists precondition" do
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, "#{base}:batchGet")
        .to_return(status: 200, body: [{ "found" => { "name" => doc_name, "fields" => {} } }].to_json)
      commit_body = nil
      stub_request(:post, commit_url).with do |req|
        commit_body = JSON.parse(req.body)
        true
      end
                                     .to_return(status: 200, body: "{}")

      client.transaction do |tx|
        ref = collection("notices").doc("fp1")
        tx.get(ref)
        tx.update(ref, { status: "skipped" })
      end

      expect(commit_body["writes"].first["currentDocument"]).to eq("exists" => true)
    end

    it "tx.delete buffers a delete write" do
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, "#{base}:batchGet")
        .to_return(status: 200, body: [{ "found" => { "name" => doc_name, "fields" => {} } }].to_json)
      commit_body = nil
      stub_request(:post, commit_url).with do |req|
        commit_body = JSON.parse(req.body)
        true
      end
                                     .to_return(status: 200, body: "{}")

      client.transaction do |tx|
        ref = collection("notices").doc("fp1")
        tx.get(ref)
        tx.delete(ref)
      end

      expect(commit_body["writes"]).to eq([{ "delete" => doc_name }])
    end

    it "delete followed by a merge-set resurrects attrs-only (no pre-delete fields)" do
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, "#{base}:batchGet").to_return(
        status: 200,
        body: [{ "found" => { "name" => doc_name,
                              "fields" => { "status" => { "stringValue" => "pending" },
                                            "title" => { "stringValue" => "Old" } } } }].to_json
      )
      stub_request(:post, commit_url).to_return(status: 200, body: "{}")

      result = client.transaction do |tx|
        ref = collection("notices").doc("fp1")
        tx.delete(ref)
        tx.set(ref, { status: "new" }, merge: true)
        tx.get(ref).data
      end

      expect(result).to eq({ status: "new" })
    end

    it "commits an empty writes list for a no-write transaction" do
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, "#{base}:batchGet")
        .to_return(status: 200, body: [{ "missing" => doc_name }].to_json)
      commit_body = nil
      stub_request(:post, commit_url).with do |req|
        commit_body = JSON.parse(req.body)
        true
      end
                                     .to_return(status: 200, body: "{}")

      result = client.transaction do |tx|
        snap = tx.get(collection("notices").doc("fp1"))
        snap.exists? ? :exists : :absent
      end

      expect(result).to eq(:absent)
      expect(commit_body["writes"]).to eq([])
    end

    it "rolls back and re-raises when the block raises" do
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      rollback_body = nil
      stub_request(:post, rollback_url).with do |req|
        rollback_body = JSON.parse(req.body)
        true
      end
                                       .to_return(status: 200, body: "{}")

      expect { client.transaction { raise ArgumentError, "boom" } }.to raise_error(ArgumentError, "boom")
      expect(rollback_body["transaction"]).to eq("tx-1")
    end

    it "drops the session even when the rollback itself fails transport-wise" do
      stub_request(:get, doc_url).to_return(status: 404, body: "{}")
      collection("notices").doc("fp1").get # establishes the thread-local session
      key = client.send(:session_key, URI(doc_url))
      expect(Thread.current[key]).not_to be_nil

      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, rollback_url).to_timeout

      expect do
        client.transaction { raise ArgumentError, "boom" }
      end.to raise_error(ArgumentError, "boom")

      expect(Thread.current[key]).to be_nil
    end

    it "retries the whole block on an ABORTED commit" do
      tx_ids = %w[tx-a tx-b]
      stub_request(:post, begin_url).to_return do |_req|
        { status: 200, body: { "transaction" => tx_ids.shift }.to_json }
      end
      commit_calls = [0]
      stub_request(:post, commit_url).to_return do |_req|
        commit_calls[0] += 1
        if commit_calls[0] == 1
          { status: 409, body: { "error" => { "status" => "ABORTED", "message" => "conflict" } }.to_json }
        else
          { status: 200, body: "{}" }
        end
      end
      attempts = [0]

      result = client.transaction do |_tx|
        attempts[0] += 1
        attempts[0]
      end

      expect(result).to eq(2)
      expect(attempts[0]).to eq(2)
    end

    it "sleeps with jittered backoff before an ABORTED retry and logs the retried success" do
      logger = double("logger")
      logged = []
      allow(logger).to receive(:info) { |*_args, **kwargs| logged << kwargs }
      retried_client = described_class.new(project_id: "test-project", credentials: credentials, logger: logger)
      sleeps = []
      allow(Kernel).to receive(:sleep) { |secs| sleeps << secs }
      tx_ids = %w[tx-a tx-b]
      stub_request(:post, begin_url).to_return do |_req|
        { status: 200, body: { "transaction" => tx_ids.shift }.to_json }
      end
      commit_calls = [0]
      stub_request(:post, commit_url).to_return do |_req|
        commit_calls[0] += 1
        if commit_calls[0] == 1
          { status: 409, body: { "error" => { "status" => "ABORTED", "message" => "conflict" } }.to_json }
        else
          { status: 200, body: "{}" }
        end
      end

      attempts = [0]
      result = retried_client.transaction do |_tx|
        attempts[0] += 1
        attempts[0]
      end

      expect(result).to eq(2)
      expect(sleeps.size).to eq(1)
      expect(sleeps.first).to be_between(0, described_class::BACKOFF_BASE_SECONDS).inclusive
      expect(logged).to contain_exactly(
        hash_including(event: "firestore_transaction_retried", attempts: 2)
      )
      expect(logged.first[:backoff_ms]).to be_between(0, (described_class::BACKOFF_BASE_SECONDS * 1000).round).inclusive
    end

    it "neither sleeps nor logs when a transaction commits on the first attempt" do
      logger = double("logger")
      allow(logger).to receive(:info)
      committed_client = described_class.new(project_id: "test-project", credentials: credentials, logger: logger)
      allow(Kernel).to receive(:sleep)
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, commit_url).to_return(status: 200, body: "{}")

      expect(committed_client.transaction { |_tx| :ok }).to eq(:ok)
      expect(Kernel).not_to have_received(:sleep)
      expect(logger).not_to have_received(:info)
    end

    it "backs off with doubling caps between attempts and raises after exhausting them" do
      sleeps = []
      allow(Kernel).to receive(:sleep) { |secs| sleeps << secs }
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, commit_url)
        .to_return(status: 409, body: { "error" => { "status" => "ABORTED", "message" => "conflict" } }.to_json)

      expect { client.transaction { |_tx| :never } }.to raise_error(described_class::Error)

      expect(sleeps.size).to eq(described_class::MAX_TRANSACTION_ATTEMPTS - 1)
      sleeps.each_with_index do |secs, index|
        expect(secs).to be_between(0, described_class::BACKOFF_BASE_SECONDS * (2**index)).inclusive
      end
    end
  end

  describe "credentials and emulator mode" do
    it "applies credentials on every request (gem-managed refresh hook)" do
      stub_request(:get, doc_url).to_return(status: 404, body: "{}")
      stub_request(:delete, doc_url).to_return(status: 200, body: "{}")

      collection("notices").doc("fp1").get
      collection("notices").doc("fp1").delete

      expect(credentials.apply_count).to eq(2)
    end

    it "sends no Authorization header and builds no credentials in emulator mode" do
      exploding = Object.new
      def exploding.apply!(*)
        raise "credentials must not be resolved in emulator mode"
      end
      emu_client = described_class.new(
        project_id: "test-project", credentials: exploding, emulator_host: "127.0.0.1:8085"
      )
      url = "http://127.0.0.1:8085/v1/projects/test-project/databases/(default)/documents/notices/fp1"
      captured_auth = :unset
      stub_request(:get, url).with do |req|
        captured_auth = req.headers["Authorization"]
        true
      end
                             .to_return(status: 404, body: "{}")

      snap = emu_client.col("notices").doc("fp1").get

      expect(snap.exists?).to be(false)
      expect(captured_auth).to be_nil
    end

    it "resolves ADC with the explicit cloud-platform + datastore scopes" do
      require "googleauth"
      scoped = FakeCredentials.new
      expect(Google::Auth).to receive(:get_application_default)
        .with(["https://www.googleapis.com/auth/cloud-platform",
               "https://www.googleapis.com/auth/datastore"])
        .and_return(scoped)
      adc_client = described_class.new(project_id: "test-project")
      stub_request(:get, doc_url).to_return(status: 404, body: "{}")

      adc_client.col("notices").doc("fp1").get

      expect(scoped.apply_count).to eq(1)
    end

    it "surfaces an initialization error when ADC resolution fails" do
      require "googleauth"
      allow(Google::Auth).to receive(:get_application_default).and_raise(StandardError, "no credentials")
      adc_client = described_class.new(project_id: "test-project")
      stub_request(:get, doc_url).to_return(status: 404, body: "{}")

      expect { adc_client.col("notices").doc("fp1").get }
        .to raise_error(described_class::Error) { |error| expect(error.status_code).to be_nil }
    end

    it "applies a bearer header from the token endpoint for service-account JSON credentials" do
      require "googleauth"
      key = OpenSSL::PKey::RSA.new(2048)
      sa_json = {
        "type" => "service_account",
        "project_id" => "test-project",
        "private_key_id" => "abc123",
        "private_key" => key.to_pem,
        "client_email" => "svc@test-project.iam.gserviceaccount.com",
        "client_id" => "1234567890",
        "token_uri" => "https://oauth2.googleapis.com/token"
      }
      token_body = { "access_token" => "ya29.sa-token", "expires_in" => 3600, "token_type" => "Bearer" }.to_json
      stub_request(:post, "https://oauth2.googleapis.com/token")
        .to_return(status: 200, body: token_body, headers: { "Content-Type" => "application/json" })
      stub_request(:post, "https://www.googleapis.com/oauth2/v4/token")
        .to_return(status: 200, body: token_body, headers: { "Content-Type" => "application/json" })
      captured_auth = nil
      stub_request(:get, doc_url).with do |req|
        captured_auth = req.headers["Authorization"]
        true
      end
                                 .to_return(status: 404, body: "{}")

      Dir.mktmpdir do |dir|
        path = File.join(dir, "sa.json")
        File.write(path, sa_json.to_json)
        with_env("GOOGLE_APPLICATION_CREDENTIALS" => path) do
          adc_client = described_class.new(project_id: "test-project")
          adc_client.col("notices").doc("fp1").get
        end
      end

      expect(captured_auth).to eq("Bearer ya29.sa-token")
    end
  end

  describe "stale-connection retry taxonomy" do
    it "retries a document GET once on a stale-connection failure" do
      calls = [0]
      stub_request(:get, doc_url).to_return do |_req|
        calls[0] += 1
        raise Timeout::Error if calls[0] == 1

        { status: 200,
          body: { "name" => doc_name, "fields" => { "title" => { "stringValue" => "Recovered" } } }.to_json }
      end

      snap = collection("notices").doc("fp1").get

      expect(snap.data[:title]).to eq("Recovered")
      expect(calls[0]).to eq(2)
    end

    it "retries an absolute-value PATCH set once on a stale-connection failure" do
      calls = [0]
      stub_request(:patch, doc_url).to_return do |_req|
        calls[0] += 1
        raise Timeout::Error if calls[0] == 1

        { status: 200, body: "{}" }
      end

      expect { collection("notices").doc("fp1").set({ status: "merged" }) }.not_to raise_error
      expect(calls[0]).to eq(2)
    end

    it "never retries a transaction commit on transport failure" do
      stub_request(:post, "#{base}:beginTransaction").to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, "#{base}:batchGet")
        .to_return(status: 200, body: [{ "found" => { "name" => doc_name, "fields" => {} } }].to_json)
      commit_stub = stub_request(:post, "#{base}:commit").to_timeout
      attempts = [0]

      expect do
        client.transaction do |tx|
          attempts[0] += 1
          ref = collection("notices").doc("fp1")
          tx.get(ref)
          tx.set(ref, { status: "approved" }, merge: true)
        end
      end.to raise_error(described_class::Error) { |error| expect(error.status_code).to be_nil }

      expect(attempts[0]).to eq(1)
      expect(commit_stub).to have_been_requested.once
    end
  end

  describe "transport failures" do
    it "raises the REST error family with nil status_code on timeout" do
      stub_request(:get, doc_url).to_timeout

      expect { collection("notices").doc("fp1").get }
        .to raise_error(described_class::Error) { |error| expect(error.status_code).to be_nil }
    end

    it "carries the HTTP status_code on server errors" do
      stub_request(:get, doc_url).to_return(status: 503, body: { "error" => { "status" => "UNAVAILABLE" } }.to_json)

      expect { collection("notices").doc("fp1").get }
        .to raise_error(described_class::Error) { |error| expect(error.status_code).to eq(503) }
    end
  end

  def with_env(overrides)
    original = overrides.keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    overrides.each { |k, v| ENV[k] = v }
    yield
  ensure
    original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end
end
