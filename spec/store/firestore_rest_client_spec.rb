# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../support/firestore_rest_client_context"

RSpec.describe SchoolBell::Store::FirestoreRestClient do
  include_context "firestore rest client"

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

    it "retries a transaction when one of its reads is aborted" do
      allow(Kernel).to receive(:sleep)
      stub_request(:post, begin_url).to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, commit_url).to_return(status: 200, body: "{}")
      stub_request(:post, "#{base}:rollback").to_return(status: 200, body: "{}")
      stub_request(:post, "#{base}:batchGet").to_return(
        { status: 409, body: [{ "error" => { "code" => 409, "status" => "ABORTED" } }].to_json },
        { status: 200, body: [{ "found" => { "name" => doc_name, "fields" => {} } }].to_json }
      )

      expect(client.transaction { |tx| tx.get(collection("notices").doc("fp1")).exists? }).to be(true)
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
end
