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

  it "persists an extracted newsletter_date and returns it as an ISO string" do
    newsletters.save("sha-date", { newsletter_title: "Week 1", status: "ok", newsletter_date: "2026-05-11" })

    expect(newsletters.get("sha-date")[:newsletter_date]).to eq("2026-05-11")
  end

  it "derives the effective date from parsed_at in local time when no date was extracted" do
    # 2026-10-11 14:00 UTC is Mon 2026-10-12 01:00 in Australia/Sydney (AEDT).
    newsletters.save("sha-legacy", { newsletter_title: "Week 1", status: "ok",
                                     parsed_at: Time.utc(2026, 10, 11, 14, 0) })

    expect(newsletters.get("sha-legacy")[:newsletter_date]).to eq("2026-10-12")
  end

  it "derives the fallback date from a DateTime parsed_at via to_time" do
    newsletters.save("sha-datetime", { newsletter_title: "Week 1", status: "ok",
                                       parsed_at: DateTime.new(2026, 5, 12, 12, 0) })

    expect(newsletters.get("sha-datetime")[:newsletter_date]).to eq("2026-05-12")
  end

  it "re-validates a malformed stored newsletter_date and falls back to parsed_at" do
    newsletters.save("sha-bad-date", { newsletter_title: "Week 1", status: "ok", newsletter_date: "not-a-date",
                                       parsed_at: Time.utc(2026, 5, 12, 12, 0) })

    expect(newsletters.get("sha-bad-date")[:newsletter_date]).to eq("2026-05-12")
  end

  it "returns a nil effective date when neither_date nor parsed_at exists" do
    newsletters.save("sha-no-date", { newsletter_title: "Week 1", status: "ok" })

    expect(newsletters.get("sha-no-date")[:newsletter_date]).to be_nil
  end

  it "persists newsletter_heading and newsletter_heading_date and returns them" do
    newsletters.save("sha-heading", { newsletter_title: "Week 9", status: "ok",
                                      newsletter_heading: "Newsletter 8th December, Term 4 Week 9",
                                      newsletter_heading_date: "2026-12-08" })

    record = newsletters.get("sha-heading")
    expect(record[:newsletter_heading]).to eq("Newsletter 8th December, Term 4 Week 9")
    expect(record[:newsletter_heading_date]).to eq("2026-12-08")
  end

  it "returns nil heading fields for legacy documents saved without them" do
    newsletters.save("sha-legacy-heading", { newsletter_title: "Week 9", status: "ok" })

    record = newsletters.get("sha-legacy-heading")
    expect(record[:newsletter_heading]).to be_nil
    expect(record[:newsletter_heading_date]).to be_nil
  end

  it "re-validates a malformed heading date to nil without substituting the scanned date for it" do
    newsletters.save("sha-bad-heading-date", { newsletter_title: "Week 1", status: "ok",
                                               newsletter_heading_date: "not-a-date",
                                               parsed_at: Time.utc(2026, 5, 12, 12, 0) })

    record = newsletters.get("sha-bad-heading-date")
    expect(record[:newsletter_heading_date]).to be_nil
    expect(record[:newsletter_date]).to eq("2026-05-12")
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
