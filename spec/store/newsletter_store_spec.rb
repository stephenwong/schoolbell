# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore_context"
require_relative "../../lib/store/newsletter_store"

RSpec.describe SchoolBell::Store::NewsletterStore do
  include_context "fake firestore"
  let(:newsletters) { described_class.new(client: fake_client, prefix: "custom_") }

  around do |example|
    original_tz = ENV.fetch("TZ", nil)
    ENV["TZ"] = "Australia/Sydney"
    example.run
  ensure
    original_tz ? ENV["TZ"] = original_tz : ENV.delete("TZ")
  end

  it "saves and reads a newsletter with expand-and-contract tolerance" do
    newsletters.save("sha256hex", { newsletter_title: "Week 3", char_count: 4200, extra_legacy: "ignored" })
    store["custom_newsletters"]["sha256hex"][:future_field] = "v8"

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

  it "gives the printed date of a newsletter, or else the day it was scanned" do
    noon = Time.utc(2026, 5, 12, 12, 0)
    rows = {
      "printed" => { newsletter_date: "2026-05-11" },
      # 14:00 UTC on 11 October is already 12 October in Sydney.
      "scanned only" => { parsed_at: Time.utc(2026, 10, 11, 14, 0) },
      "scan time as a DateTime" => { parsed_at: DateTime.new(2026, 5, 12, 12, 0) },
      "unreadable printed date" => { newsletter_date: "not-a-date", parsed_at: noon },
      "neither" => {}
    }
    results = rows.to_h do |name, attrs|
      newsletters.save(name, attrs)
      [name, newsletters.get(name)[:newsletter_date]]
    end

    expect(results).to eq(
      "printed" => "2026-05-11", "scanned only" => "2026-10-12", "scan time as a DateTime" => "2026-05-12",
      "unreadable printed date" => "2026-05-12", "neither" => nil
    )
  end

  it "gives the heading and its date, without using the scan date for it" do
    heading = "Newsletter 8th December, Term 4 Week 9"
    rows = {
      "both" => { newsletter_heading: heading, newsletter_heading_date: "2026-12-08" },
      "neither" => {},
      "unreadable date" => { newsletter_heading_date: "not-a-date", parsed_at: Time.utc(2026, 5, 12, 12, 0) }
    }
    results = rows.to_h do |name, attrs|
      newsletters.save(name, attrs)
      [name, newsletters.get(name).values_at(:newsletter_heading, :newsletter_heading_date)]
    end

    expect(results).to eq("both" => [heading, "2026-12-08"], "neither" => [nil, nil], "unreadable date" => [nil, nil])
  end

  it "lists every newsletter, however many there are" do
    store["custom_newsletters"] = (1..120).to_h { |i| [format("sha-%03d", i), { status: "ok" }] }

    expect(newsletters.list.size).to eq(120)
  end

  it "reads the date from the heading of a record saved before its kind of heading could be read" do
    newsletters.save("sha-old", { status: "ok", newsletter_heading: "Newsletter 1 st December, Term 4 Week 8",
                                  newsletter_heading_date: nil, parsed_at: Time.utc(2026, 12, 9, 12, 0) })

    expect(newsletters.get("sha-old")[:newsletter_heading_date]).to eq("2026-12-01")
  end

  it "clears heading fields when explicitly saved present-nil" do
    newsletters.save("sha-clear-heading", { newsletter_title: "Week 9", status: "ok",
                                            newsletter_heading: "Newsletter 8th December, Term 4 Week 9",
                                            newsletter_heading_date: "2026-12-08" })
    retried = newsletters.save("sha-clear-heading", { newsletter_title: "Week 9", status: "ok",
                                                      newsletter_heading: nil, newsletter_heading_date: nil })

    expect(retried[:newsletter_heading]).to be_nil
    expect(retried[:newsletter_heading_date]).to be_nil
    expect(newsletters.get("sha-clear-heading")[:newsletter_heading]).to be_nil
  end

  it "saves a newsletter to expire 365 days on" do
    now = Time.utc(2026, 5, 1, 12, 0, 0)
    allow(Time).to receive(:now).and_return(now)
    newsletters.save("sha-ttl", status: "ok")

    expect(store.dig("custom_newsletters", "sha-ttl", :expires_at)).to eq(now + (365 * 86_400))
  end

  it "wraps save in a Firestore transaction" do
    expect(fake_client).to receive(:transaction).once.and_call_original
    newsletters.save("sha-tx", status: "ok")
  end

  it "deletes only the target newsletter document and returns true" do
    newsletters.save("sha-del", { newsletter_title: "Week 9", status: "ok" })
    newsletters.save("sha-keep", { newsletter_title: "Week 10", status: "ok" })

    expect(newsletters.delete("sha-del")).to be(true)

    expect(newsletters.get("sha-del")).to be_nil
    expect(newsletters.get("sha-keep")[:newsletter_title]).to eq("Week 10")
  end

  it "raises NotFoundError when deleting a missing newsletter" do
    expect { newsletters.delete("missing-sha") }
      .to raise_error(SchoolBell::Store::NotFoundError, /Newsletter missing-sha not found/)
  end
end
