# frozen_string_literal: true

require "spec_helper"
require "date"
require "json"
require_relative "../../lib/routes/demo/sample_data"

RSpec.describe SchoolBell::DemoSampleData do
  it "parses the sample file once for events and routines" do
    expect(described_class.sample_json).to be(described_class.sample_json)
    expect(described_class.sample_json).to include("events", "routines")
  end

  it "keeps allowed demo statuses and falls back to pending for anything else" do
    allowed = %w[pending approved skipped]

    expect(["approved", "bogus", nil].map { |status| described_class.demo_status(status, allowed) })
      .to eq(%w[approved pending pending])
  end

  it "includes multiple events well into the future, exactly one dated event in the past, and one undated event" do
    raw = JSON.parse(File.read(described_class::SAMPLE_JSON_PATH))
    events = raw.fetch("events")
    dates = events.filter_map { |ev| ev["start_date"] && Date.parse(ev["start_date"]) }
    reference_today = Date.new(2026, 12, 21)

    past_dates = dates.select { |date| date < reference_today }
    future_dates = dates.select { |date| date > reference_today + 365 }

    expect(past_dates.size).to eq(1)
    expect(future_dates.size).to eq(dates.size - 1)
    expect(future_dates.size).to be >= 3
    expect(events.count { |ev| ev["start_date"].nil? }).to eq(1)
  end

  it "links demo events and routines to demo newsletters (except the manual routine) with valid statuses" do
    events = described_class.demo_events_template
    routines = described_class.demo_routines_template
    newsletter_ids = described_class::DEMO_NEWSLETTERS.map { |nl| nl[:sha256] }
    linked = events + routines

    expect(linked.map { |record| record[:newsletter_sha256] }.uniq)
      .to match_array(["demo-n-1", "demo-n-2", "demo-n-3", "demo-n-6", nil])
    expect(linked.map { |record| record[:newsletter_sha256] } - newsletter_ids - [nil]).to be_empty
    expect(events.map { |ev| ev[:status] } - %w[pending approved skipped]).to be_empty
    expect(routines.map { |rt| rt[:status] } - %w[pending synced skipped]).to be_empty
    expect(events.select { |ev| ev[:status] == "approved" }.map { |ev| ev[:sync_status] }).to all(eq("demo_synced"))
    expect(routines.select { |rt| rt[:status] == "synced" }.map { |rt| rt[:sync_status] }).to all(eq("demo_synced"))
  end
end
