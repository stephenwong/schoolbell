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

  it "dates every newsletter before the upcoming events and deadlines it announced" do
    printed = described_class::DEMO_NEWSLETTERS.to_h { |nl| [nl[:sha256], nl[:newsletter_heading_date]] }
    upcoming = described_class.demo_events_template.select { |ev| ev[:start_date].to_s > "2026-12-21" }

    expect(upcoming.size).to be >= 3
    upcoming.each do |event|
      issue = printed.fetch(event[:newsletter_sha256])
      expect(issue).to be_between("#{event[:start_date][0, 4]}-01-01", event[:deadline] || event[:start_date])
    end
  end

  # A later change of dates could otherwise leave the sample week empty.
  it "fills the sample week with a routine for each child, an event and a due date for a later event" do
    week = (0..6).map { |days| described_class::DEMO_TODAY + days }
    days = week.map(&:iso8601)
    events, routines = [described_class.demo_events_template, described_class.demo_routines_template]
                       .map { |records| records.reject { |record| record[:status] == "skipped" } }
    running = routines.select do |routine|
      week.any? do |day|
        day.iso8601.between?(routine[:start_date], routine[:end_date]) &&
          routine[:days_of_week].include?(day.strftime("%^a")[0, 2])
      end
    end
    due_later = events.select { |ev| days.include?(ev[:deadline]) && ev[:start_date].to_s > days.last }

    found = described_class::DEMO_CHILDREN.to_h do |child|
      [child[:name], running.select { |routine| routine[:year_groups].include?(child[:year_group]) }.map { it[:title] }]
    end
    found["events"] = events.select { |ev| days.include?(ev[:start_date]) && ev[:year_groups] == ["K-6"] }
                            .map { |ev| ev[:title] }
    found["due"] = due_later.map { |ev| ev[:title] }
    expect(found).to eq("Mia" => ["Library Day", "Daily fruit and water bottle check"],
                        "Jack" => ["Sports Days", "Choir rehearsal"],
                        "events" => ["Possible Book Fair Afternoon"], "due" => ["Stage 2 Zoo Excursion"])
  end

  it "prints the date, term and week that the newsletter really had" do
    described_class::DEMO_NEWSLETTERS.each do |newsletter|
      date = Date.iso8601(newsletter[:newsletter_heading_date])
      term, week = SchoolBell::TermCalendar.term_week_for(date).values_at(:term, :week)
      expect(newsletter[:newsletter_heading])
        .to match(/\ANewsletter #{date.day}(st|nd|rd|th) #{date.strftime("%B")}, Term #{term} Week #{week}\z/)
    end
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
