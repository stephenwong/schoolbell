# frozen_string_literal: true

require "spec_helper"
require "json"
require_relative "../../support/firestore_rest_client_context"

RSpec.describe SchoolBell::Store::FirestoreRestClient do
  include_context "firestore rest client"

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
end
