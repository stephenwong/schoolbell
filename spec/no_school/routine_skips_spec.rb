# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/no_school"

RSpec.describe SchoolBell::NoSchool, "#skips_for" do
  let(:today) { Date.new(2027, 2, 8) }
  let(:weekdays) { %w[MO TU WE TH FR] }

  def skips(events: [], dates: [], children: [], today: self.today, **routine)
    described_class.new(events: events, dates: dates, children: children)
                   .skips_for({ days_of_week: ["MO"], start_date: "2027-02-08", end_date: "2027-04-09",
                                year_groups: [], **routine }, today: today)
  end

  def isos(dates) = dates.map(&:iso8601)
  def day_off(iso, **) = { status: "approved", no_school: true, start_date: iso, year_groups: [], ** }

  it "lists the days off on the routine's own weekdays and dates" do
    event = day_off("2027-03-08")
    lists = {
      "one term" => {}, "with a pupil-free day" => { events: [event] },
      "another weekday" => { events: [event], days_of_week: ["TU"] },
      "two terms" => { end_date: "2027-05-10" },
      "the first day off" => { events: [day_off("2027-02-08")] },
      "runs without school" => { events: [event], runs_without_school: true },
      "every second Monday, on that week" => { events: [event], repeats: "fortnightly", fortnight_from: "2027-02-08" },
      "every second Monday, on the other week" => { events: [event], repeats: "fortnightly",
                                                    fortnight_from: "2027-02-01" },
      "last Monday" => { repeats: "monthly", month_week: -1 },
      "a week not known" => { events: [event], repeats: "fortnightly" },
      "one sibling off" => { events: [day_off("2027-03-08", year_groups: ["Year 3"])], end_date: "2027-03-15",
                             children: [{ name: "Mia", year_group: "Year 3" }, { name: "Jo", year_group: "Year 5" }] }
    }.transform_values { |options| isos(skips(**options).dates) }

    expect(lists).to eq(
      "one term" => ["2027-03-29"], "with a pupil-free day" => %w[2027-03-08 2027-03-29], "another weekday" => [],
      "two terms" => %w[2027-03-29 2027-04-12 2027-04-19 2027-04-26],
      "the first day off" => %w[2027-02-08 2027-03-29], "runs without school" => [],
      "every second Monday, on that week" => ["2027-03-08"], "every second Monday, on the other week" => ["2027-03-29"],
      "last Monday" => ["2027-03-29"], "a week not known" => [], "one sibling off" => []
    )
  end

  it "checks up to the end date, or the end of the term table" do
    seen = [{}, { end_date: nil }, { end_date: "2099-06-30" }, { runs_without_school: true }].map do |options|
      skips(**options).covered_until.iso8601
    end

    table_end = "#{SchoolBell::TermCalendar::NSW_TERMS.keys.max}-12-31"

    expect(seen).to eq(["2027-04-09", table_end, table_end, "2027-04-09"])
  end

  it "starts a routine with no start date today, or on the day it was saved once it is in Google" do
    # The children start on Wednesday 3 February.
    saved = { start_date: nil, created_at: Time.new(2027, 1, 20, 9), today: Date.new(2027, 1, 27),
              days_of_week: ["TU"] }
    linked = saved.merge(cal_event_id: "c1", sync_status: "synced")

    found = [saved, linked].map { |options| isos(skips(**options).dates) }
    expect(found).to eq([["2027-02-02"], %w[2027-01-26 2027-02-02]])
  end

  describe "with more dates than Google takes" do
    let(:every_day) { { days_of_week: weekdays, end_date: nil } }
    # A Settings range of eight weeks each year.
    let(:typed) do
      (2027..2030).map { |year| { start_date: "#{year}-05-03", end_date: "#{year}-06-25", year_groups: [] } }
    end

    it "keeps the nearest ones, and says how far they go" do
      found = skips(dates: typed, **every_day)

      expect(found.dates.size).to eq(described_class::MAX_SKIPS)
      expect(found.covered_until).to eq(found.dates.last)
      expect(found.upcoming.first(described_class::MAX_SKIPS)).to eq(found.dates)
    end

    it "fills the room that is left with past ones, latest first" do
      found = skips(start_date: "2025-02-06", today: Date.new(2027, 12, 1), days_of_week: weekdays,
                    end_date: "2030-12-31")
      past = found.dates.select { |date| date < Date.new(2027, 12, 1) }

      expect(found.dates.size).to eq(described_class::MAX_SKIPS)
      expect(found.dates).to eq(found.dates.sort)
      expect(past.last).to eq(Date.new(2027, 10, 8))
      expect(found.dates.first).to be > Date.new(2025, 9, 1)
      expect(found.covered_until).to eq(Date.new(2030, 12, 31))
    end
  end
end
