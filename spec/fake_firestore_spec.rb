# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_firestore"

RSpec.describe FakeFirestore do
  let(:data) { { "items" => { "a" => { status: "pending" }, "b" => { status: "skipped" } } } }
  let(:client) { FakeFirestore::Client.new(data) }

  it "supports equality where queries and rejects unsupported operators" do
    expect(client.col("items").where(:status, :==, "pending").get.map(&:document_id)).to eq(["a"])
    expect(client.col("items").where(:status, "==", "skipped").get.map(&:document_id)).to eq(["b"])

    expect { client.col("items").where(:status, :!=, "skipped") }
      .to raise_error(ArgumentError, /Unsupported FakeFirestore where operator/)
  end
end
