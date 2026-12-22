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

  describe "start_after cursors" do
    it "rejects start_after when a non-__name__ order_by field was set" do
      expect { client.col("items").order_by(:status).start_after("a") }
        .to raise_error(ArgumentError, /start_after.*__name__/)
    end

    it "allows start_after with __name__ ordering and with no ordering" do
      expect(client.col("items").order_by(:__name__).start_after("a").get.map(&:document_id)).to eq(["b"])
      expect(client.col("items").start_after("a").get.map(&:document_id)).to include("b")
    end
  end

  describe "batch commit" do
    it "applies nothing when an update targets a missing document mid-batch" do
      expect do
        client.batch do |batch|
          batch.update(client.col("items").doc("a"), { status: "approved" })
          batch.update(client.col("items").doc("missing"), { status: "approved" })
          batch.update(client.col("items").doc("b"), { status: "approved" })
        end
      end.to raise_error(RuntimeError, "Not found")

      expect(data["items"]["a"]).to eq({ status: "pending" })
      expect(data["items"]["b"]).to eq({ status: "skipped" })
    end

    it "does not leak earlier deletes or sets when a later op fails" do
      expect do
        client.batch do |batch|
          batch.delete(client.col("items").doc("a"))
          batch.set(client.col("items").doc("c"), { status: "pending" })
          batch.update(client.col("items").doc("missing"), { status: "approved" })
        end
      end.to raise_error(RuntimeError, "Not found")

      expect(data["items"]["a"]).to eq({ status: "pending" })
      expect(data["items"]).not_to have_key("c")
    end

    it "fails a batch that updates a document deleted earlier in the same batch, leaving it intact" do
      expect do
        client.batch do |batch|
          batch.delete(client.col("items").doc("a"))
          batch.update(client.col("items").doc("a"), { status: "approved" })
        end
      end.to raise_error(RuntimeError, "Not found")

      expect(data["items"]["a"]).to eq({ status: "pending" })
    end

    it "applies every op when all batch ops are valid, including set-then-update of a new document" do
      client.batch do |batch|
        batch.update(client.col("items").doc("a"), { status: "approved" })
        batch.set(client.col("items").doc("c"), { status: "pending" })
        batch.update(client.col("items").doc("c"), { status: "approved" })
        batch.delete(client.col("items").doc("b"))
      end

      expect(client.col("items").doc("a").get.data).to eq({ status: "approved" })
      expect(client.col("items").doc("c").get.data).to eq({ status: "approved" })
      expect(client.col("items").doc("b").get.exists?).to be(false)
    end
  end
end
