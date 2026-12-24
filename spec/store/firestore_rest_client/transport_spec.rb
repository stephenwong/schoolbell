# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"
require "tmpdir"
require_relative "../../support/firestore_rest_client_context"

RSpec.describe SchoolBell::Store::FirestoreRestClient do
  include_context "firestore rest client"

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

    it "never retries a transaction commit on transport failure, but lets go of the documents" do
      stub_request(:post, "#{base}:beginTransaction").to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
      stub_request(:post, "#{base}:batchGet")
        .to_return(status: 200, body: [{ "found" => { "name" => doc_name, "fields" => {} } }].to_json)
      commit_stub = stub_request(:post, "#{base}:commit").to_timeout
      rollback_stub = stub_request(:post, "#{base}:rollback").with(body: { "transaction" => "tx-1" }.to_json)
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
      expect(rollback_stub).to have_been_requested.once
    end
  end

  describe "transport failures" do
    it "raises the REST error family with nil status_code on timeout" do
      stub_request(:get, doc_url).to_timeout

      expect { collection("notices").doc("fp1").get }
        .to raise_error(described_class::Error) { |error| expect(error.status_code).to be_nil }
    end

    # Queries and transaction reads are streamed, so Google wraps their errors in an array.
    it "reads the status of an error that comes in an array" do
      error = [{ "error" => { "code" => 429, "status" => "RESOURCE_EXHAUSTED" } }]
      stub_request(:post, "#{base}:runQuery").to_return(status: 429, body: error.to_json)

      expect { collection("notices").get }.to raise_error(described_class::Error) { |raised|
        expect([raised.status_code, raised.api_status]).to eq([429, "RESOURCE_EXHAUSTED"])
      }
    end

    it "raises an error that arrives partway through a successful answer" do
      found = { "document" => { "name" => doc_name, "fields" => {} } }
      error = { "error" => { "code" => 503, "status" => "UNAVAILABLE" } }
      stub_request(:post, "#{base}:runQuery").to_return(status: 200, body: [found, error].to_json)
      stub_request(:post, "#{base}:batchGet").to_return(status: 200, body: [error].to_json)

      expect { collection("notices").get }.to raise_error(described_class::UnavailableError)
      expect { client.get_document("notices/fp1", transaction: "tx-1") }
        .to raise_error(described_class::UnavailableError)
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
