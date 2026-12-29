# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/routine_days"

RSpec.describe SchoolBell::RoutineDays do
  def days(**routine) = described_class.new({ days_of_week: ["TU"], **routine })

  # The dates from one day to another, as "2 Feb" or "2 Feb 2028".
  def between(first, last, **routine)
    days(**routine).between(Date.iso8601(first), Date.iso8601(last)).map(&:iso8601)
  end

  it "gives a routine's dates in a range" do
    fortnightly = { repeats: "fortnightly", fortnight_from: "2027-12-06" }
    monthly = { repeats: "monthly" }
    seen = {
      "weekly" => between("2027-02-01", "2027-02-16"),
      "weekly on two days" => between("2027-02-01", "2027-02-09", days_of_week: %w[tu MO]),
      "every two weeks over a year end" => between("2027-12-08", "2028-01-20", **fortnightly),
      "every two weeks before its first week" => between("2027-11-08", "2027-11-30", **fortnightly),
      "two days in the same week" => between("2027-12-08", "2027-12-25", days_of_week: %w[MO FR], **fortnightly),
      "first Tuesday" => between("2027-02-01", "2027-04-30", month_week: 1, **monthly),
      "first Tuesday, from the middle of the month" => between("2027-02-03", "2027-03-31", month_week: 1, **monthly),
      # March 2027 has five Tuesdays, and February has four.
      "fourth Tuesday" => between("2027-02-01", "2027-03-31", month_week: 4, **monthly),
      "last Tuesday" => between("2027-02-01", "2027-03-31", month_week: "-1", **monthly)
    }

    expect(seen).to eq(
      "weekly" => %w[2027-02-02 2027-02-09 2027-02-16],
      "weekly on two days" => %w[2027-02-01 2027-02-02 2027-02-08 2027-02-09],
      "every two weeks over a year end" => %w[2027-12-21 2028-01-04 2028-01-18],
      "every two weeks before its first week" => %w[2027-11-09 2027-11-23],
      "two days in the same week" => %w[2027-12-10 2027-12-20 2027-12-24],
      "first Tuesday" => %w[2027-02-02 2027-03-02 2027-04-06],
      "first Tuesday, from the middle of the month" => %w[2027-03-02],
      "fourth Tuesday" => %w[2027-02-23 2027-03-23], "last Tuesday" => %w[2027-02-23 2027-03-30]
    )
  end

  it "has no dates until its pattern is settled" do
    unsettled = [
      { repeats: "fortnightly" }, { repeats: "fortnightly", fortnight_from: "" },
      { repeats: "fortnightly", fortnight_from: "soon" }, { repeats: "monthly" },
      { repeats: "monthly", month_week: 5 }, { repeats: "monthly", month_week: 1, days_of_week: %w[TU TH] },
      { repeats: "monthly", month_week: 1, days_of_week: [] }
    ]

    expect(unsettled.map { |routine| [days(**routine).settled?, between("2027-01-01", "2027-12-31", **routine)] })
      .to all(eq([false, []]))
    expect([{}, { repeats: "yearly" }, { repeats: "weekly", month_week: 9 }, { days_of_week: [] }]
      .map { |routine| days(**routine).settled? }).to all(be(true))
  end

  # What is saved as its first or last day is for the caller to check, so that a
  # blank first day isn't taken for today.
  it "checks a single date without a first or last day" do
    routine = { repeats: "fortnightly", fortnight_from: "2027-02-01", start_date: "2027-03-01", end_date: "2027-03-31" }

    expect(%w[2027-01-19 2027-01-26 2027-04-13 2027-04-14].map { |iso| days(**routine).on?(Date.iso8601(iso)) })
      .to eq([true, false, true, false])
  end

  it "compares two patterns as what a parent would see" do
    same = {
      "nothing saved is weekly" => [{}, { repeats: "weekly" }],
      "leftovers from another choice" => [{}, { repeats: "weekly", month_week: 2, fortnight_from: "2027-02-01" }],
      "Mondays 14 days apart" => [{ repeats: "fortnightly", fortnight_from: "2027-02-01" },
                                  { repeats: "fortnightly", fortnight_from: "2027-02-15" }],
      "text and number" => [{ repeats: "monthly", month_week: "2" }, { repeats: "monthly", month_week: 2 }]
    }
    other = {
      "the other week" => [{ repeats: "fortnightly", fortnight_from: "2027-02-01" },
                           { repeats: "fortnightly", fortnight_from: "2027-02-08" }],
      "week not known" => [{ repeats: "fortnightly" }, { repeats: "fortnightly", fortnight_from: "2027-02-08" }],
      "weekly and not known" => [{}, { repeats: "fortnightly" }],
      "another week of the month" => [{ repeats: "monthly", month_week: 1 }, { repeats: "monthly", month_week: -1 }]
    }
    compare = ->(rows) { rows.transform_values { |pair| pair.map { |routine| days(**routine).pattern }.uniq.one? } }

    expect(compare.call(same).values).to all(be(true))
    expect(compare.call(other).values).to all(be(false))
  end

  it "reads records with text keys, and finds the Monday of any day" do
    record = { "days_of_week" => ["FR"], "repeats" => "monthly", "month_week" => "-1" }

    expect(described_class.new(record).on?(Date.new(2027, 2, 26))).to be(true)
    expect([Date.new(2027, 2, 1), Date.new(2027, 2, 7)].map { |date| described_class.monday_of(date).iso8601 })
      .to eq(%w[2027-02-01 2027-02-01])
    expect(described_class.new(record).first_from(Date.new(2027, 2, 27))).to eq(Date.new(2027, 3, 26))
    # As far apart as two dates can be: Tuesday 1 June, then Tuesday 6 July.
    expect(days(repeats: "monthly", month_week: 1).first_from(Date.new(2027, 6, 2))).to eq(Date.new(2027, 7, 6))
    expect(days(repeats: "fortnightly").first_from(Date.new(2027, 2, 1))).to be_nil
  end
end
