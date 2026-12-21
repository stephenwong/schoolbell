# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../../lib/store/newsletter_store"

RSpec.describe SchoolBell::Store::NewsletterStore do
  let(:store) { {} }
  let(:fake_client) { FakeFirestore::Client.new(store) }
  let(:newsletters) { described_class.new(client: fake_client, prefix: "staging_") }

  it "saves and reads a newsletter with expand-and-contract tolerance" do
    newsletters.save("sha256hex", { newsletter_title: "Week 3", char_count: 4200, extra_legacy: "ignored" })
    store["staging_newsletters"]["sha256hex"][:future_field] = "v8"

    record = newsletters.get("sha256hex")
    expect(record[:sha256]).to eq("sha256hex")
    expect(record[:newsletter_title]).to eq("Week 3")
    expect(record[:char_count]).to eq(4200)
    expect(record).not_to have_key(:future_field)
  end

  it "preserves created_at when updating an existing newsletter" do
    first = newsletters.save("sha256hex", { newsletter_title: "Week 3", page_count: 4 })
    updated = newsletters.save("sha256hex", { newsletter_title: "Week 3 Revised", page_count: 5 })

    expect(updated[:created_at]).to eq(first[:created_at])
    expect(updated[:newsletter_title]).to eq("Week 3 Revised")
  end

  it "returns nil when newsletter does not exist" do
    expect(newsletters.get("missing")).to be_nil
  end

  it "lists newsletters with status, error_reason, model_used, and parsed_at" do
    now = Time.now.utc
    newsletters.save("sha1", { newsletter_title: "Week 1", status: "ok", model_used: "gemini-3.5-flash-lite",
                               parsed_at: now })
    newsletters.save("sha2", { source_url: "https://school.test/n.pdf", status: "failed",
                               error_reason: "Quota exceeded" })

    list = newsletters.list
    expect(list.size).to eq(2)
    ok = list.find { |n| n[:sha256] == "sha1" }
    expect(ok[:status]).to eq("ok")
    expect(ok[:model_used]).to eq("gemini-3.5-flash-lite")
    expect(ok[:parsed_at]).to eq(now)
    failed = list.find { |n| n[:sha256] == "sha2" }
    expect(failed[:status]).to eq("failed")
    expect(failed[:error_reason]).to eq("Quota exceeded")
  end

  it "clears error_reason when explicitly saved with error_reason: nil on retry" do
    newsletters.save("sha-retry", status: "failed", error_reason: "Quota exceeded")
    retried = newsletters.save("sha-retry", status: "ok", error_reason: nil)

    expect(retried[:error_reason]).to be_nil
    expect(newsletters.get("sha-retry")[:error_reason]).to be_nil
  end

  it "wraps save in a Firestore transaction" do
    expect(fake_client).to receive(:transaction).once.and_call_original
    newsletters.save("sha-tx", status: "ok")
  end
end
