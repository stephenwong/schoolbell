# frozen_string_literal: true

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

RSpec.shared_context "firestore rest client" do
  subject(:client) do
    described_class.new(project_id: "test-project", credentials: credentials)
  end

  let(:credentials) { FakeCredentials.new }
  let(:base) { "https://firestore.googleapis.com/v1/projects/test-project/databases/(default)/documents" }
  let(:doc_url) { "#{base}/notices/fp1" }
  let(:doc_name) { "projects/test-project/databases/(default)/documents/notices/fp1" }

  def collection(name) = client.col(name)

  # Answers 200 and returns the list that each sent body is added to.
  def record_bodies(method, url)
    bodies = []
    stub_request(method, url)
      .with { |request| bodies << JSON.parse(request.body) }
      .to_return(status: 200, body: "{}")
    bodies
  end

  # A transaction begins as tx-1, and each read finds a document with these fields.
  def stub_transaction(fields: {})
    stub_request(:post, "#{base}:beginTransaction").to_return(status: 200, body: { "transaction" => "tx-1" }.to_json)
    stub_request(:post, "#{base}:batchGet")
      .to_return(status: 200, body: [{ "found" => { "name" => doc_name, "fields" => fields } }].to_json)
  end
end
