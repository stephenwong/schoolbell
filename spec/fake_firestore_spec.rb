# frozen_string_literal: true

require "spec_helper"
require_relative "support/fake_firestore"

RSpec.describe FakeFirestore do
  let(:data) { { "items" => { "a" => { status: "pending" }, "b" => { status: "skipped" } } } }
  let(:client) { FakeFirestore::Client.new(data) }

  it "supports equality where queries" do
    expect(client.col("items").where(:status, :==, "pending").get.map(&:document_id)).to eq(["a"])
    expect(client.col("items").where(:status, "==", "skipped").get.map(&:document_id)).to eq(["b"])
  end

  it "rejects unsupported operators" do
    expect { client.col("items").where(:status, :!=, "skipped") }
      .to raise_error(ArgumentError, /Unsupported FakeFirestore where operator/)
  end

  it "pages after the given id only when ordered by __name__" do
    expect(client.col("items").order_by(:__name__).start_after("a").get.map(&:document_id)).to eq(["b"])
    expect { client.col("items").start_after("a") }.to raise_error(ArgumentError, /order_by/)
  end

  it "refuses any ordering but __name__" do
    expect { client.col("items").order_by(:status) }.to raise_error(ArgumentError, /only orders by __name__/)
  end

  it "refuses reads and writes around an open transaction, and a closed transaction" do
    doc = client.col("items").doc("a")
    expect { client.transaction { doc.get } }.to raise_error(/outside the open transaction/)
    expect { client.transaction { doc.set({ status: "x" }) } }.to raise_error(/outside the open transaction/)
    expect { client.transaction { client.col("items").get } }.to raise_error(/outside the open transaction/)

    closed = client.transaction { |tx| tx }
    expect { closed.get(doc) }.to raise_error(/after it closed/)
  end

  describe "transaction rollback" do
    it "discards writes and re-raises when the block raises" do
      expect do
        client.transaction do |tx|
          tx.update(client.col("items").doc("a"), { status: "approved" })
          tx.delete(client.col("items").doc("b"))
          tx.set(client.col("items").doc("c"), { status: "pending" })
          raise "boom"
        end
      end.to raise_error(RuntimeError, "boom")

      expect(data["items"]["a"]).to eq({ status: "pending" })
      expect(data["items"]["b"]).to eq({ status: "skipped" })
      expect(data["items"]).not_to have_key("c")
    end

    it "rolls back nested year_groups array mutations on raise" do
      client.col("items").doc("a").set({ year_groups: ["Year 1"] }, merge: true)

      expect do
        client.transaction do |tx|
          tx.get(client.col("items").doc("a")).data[:year_groups] << "Year 2"
          raise "boom"
        end
      end.to raise_error(RuntimeError, "boom")

      expect(data["items"]["a"][:year_groups]).to eq(["Year 1"])
    end

    it "returns the block value and keeps writes on success" do
      result = client.transaction do |tx|
        tx.update(client.col("items").doc("a"), { status: "approved" })
        :committed
      end

      expect(result).to eq(:committed)
      expect(data["items"]["a"]).to eq({ status: "approved" })
    end
  end
end
