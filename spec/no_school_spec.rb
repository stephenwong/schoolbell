# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/no_school"

RSpec.describe SchoolBell::NoSchool do
  let(:mia) { { name: "Mia", year_group: "Year 3" } }
  let(:jack) { { name: "Jack", year_group: "Year 5" } }
  let(:friday) { "2027-06-11" }

  def rule(events: [], dates: [], children: [mia, jack])
    described_class.new(events: events, dates: dates, children: children)
  end

  def event(**) = { title: "Staff day", status: "approved", no_school: true, start_date: friday, year_groups: [], ** }

  def typed(**) = { start_date: friday, end_date: nil, label: "Staff day", year_groups: [], ** }

  def off?(rule, iso, years) = rule.off?(Date.iso8601(iso), years)

  it "takes a day off from each source, for everyone", :aggregate_failures do
    overnight = event(start_date: "2027-06-10", start_time: "09:00", end_date: friday, end_time: "00:00")
    seen = {
      "a school day" => [rule, friday],
      "a weekend" => [rule, "2027-06-12"],
      "a public holiday" => [rule, "2027-06-14"],
      "the school holidays" => [rule, "2027-07-05"],
      "a day before the children start" => [rule, "2027-07-19"],
      "a year with no table" => [rule, "2099-01-06"],
      "a ticked event" => [rule(events: [event]), friday],
      "a typed date" => [rule(dates: [typed]), friday],
      "the middle of a typed range" => [rule(dates: [typed(start_date: "2027-06-09", end_date: "2027-06-15")]), friday],
      "the last day of an event" => [rule(events: [event(start_date: "2027-06-10", end_date: friday)]), friday],
      "a last day before the first" => [rule(events: [event(end_date: "2027-06-01")]), friday],
      "an event that ended at midnight" => [rule(events: [overnight]), friday],
      "an all-day event with a leftover midnight" => [rule(events: [overnight.merge(all_day: true)]), friday],
      "an event that ends at midnight on its only day" => [rule(events: [overnight.merge(start_date: friday)]), friday]
    }.transform_values { |rule, iso| off?(rule, iso, ["Year 3"]) }

    expect(seen).to eq(
      "a school day" => false, "a weekend" => false, "a public holiday" => true, "the school holidays" => true,
      "a day before the children start" => true, "a year with no table" => false, "a ticked event" => true,
      "a typed date" => true, "the middle of a typed range" => true, "the last day of an event" => true,
      "a last day before the first" => true, "an event that ended at midnight" => false,
      "an all-day event with a leftover midnight" => true, "an event that ends at midnight on its only day" => true
    )
  end

  it "counts only a ticked event with a date that isn't skipped or merged" do
    seen = {
      "ticked and to review" => { status: "pending" }, "unticked" => { no_school: false },
      "no answer" => { no_school: nil, title: "Pupil Free Day" }, "skipped" => { status: "skipped" },
      "merged" => { status: "merged" }, "undated" => { start_date: nil },
      "deleted from Google" => { sync_status: "detached" }
    }.transform_values { |fields| off?(rule(events: [event(**fields)]), friday, []) }

    expect(seen).to eq("ticked and to review" => true, "unticked" => false, "no answer" => false, "skipped" => false,
                       "merged" => false, "undated" => false, "deleted from Google" => true)
  end

  it "needs every child that a routine is for to be off" do
    year3 = event(year_groups: ["Year 3"])
    year5 = event(year_groups: ["Year 5"])
    seen = {
      "one of two children" => [rule(events: [year3]), ["Years 3-6"]],
      "the only matching child" => [rule(events: [year3]), ["Year 3"]],
      "both, from two events" => [rule(events: [year3, year5]), ["Years 3-6"]],
      "both, for a routine with no years" => [rule(events: [year3, year5]), []],
      "whole school" => [rule(events: [event(year_groups: ["K-6"])]), []],
      "a range of years" => [rule(events: [event(year_groups: ["Stage 2 and Years 5/6"])]), ["K-6"]],
      "no matching child, its years off" => [rule(events: [year3], children: []), ["Yr 3"]],
      "no matching child, some years off" => [rule(events: [year3], children: []), ["Years 3-4"]],
      "no children and no years" => [rule(events: [year3], children: []), []],
      "no children, no years, everyone off" => [rule(events: [event], children: []), []],
      "a label that isn't a year" => [rule(events: [year3]), ["Choir"]],
      "that label, everyone off" => [rule(events: [event]), ["Choir"]]
    }.transform_values { |rule, years| off?(rule, friday, years) }

    expect(seen).to eq(
      "one of two children" => false, "the only matching child" => true, "both, from two events" => true,
      "both, for a routine with no years" => true, "whole school" => true, "a range of years" => true,
      "no matching child, its years off" => true, "no matching child, some years off" => false,
      "no children and no years" => false, "no children, no years, everyone off" => true,
      "a label that isn't a year" => false, "that label, everyone off" => true
    )
  end

  it "says why there is no school" do
    dates = [typed(start_date: "2027-06-14", label: "Show day")]
    reasons = rule(events: [event(year_groups: ["Year 3"])], dates: dates)
    seen = [friday, "2027-06-14", "2027-07-05", "2027-12-27", "2027-06-10"].to_h do |iso|
      [iso, reasons.reasons_on(Date.iso8601(iso)).map { |reason| [reason.kind, reason.label, reason.year_groups] }]
    end

    expect(seen).to eq(
      friday => [[:event, "Staff day", ["Year 3"]]],
      "2027-06-14" => [[:typed, "Show day", []], [:public_holiday, "King's Birthday", []]],
      "2027-07-05" => [[:holidays, "School holidays", []]],
      "2027-12-27" => [[:public_holiday, "Christmas Day holiday", []], [:holidays, "School holidays", []]],
      "2027-06-10" => []
    )
  end

  it "suggests the tick from the title" do
    suggested = ["Pupil Free Day", "Pupil-free day", "Student free day", "No School for Students",
                 "Public Holiday - No School", "No school Monday", "School closed: Pupil Free Day",
                 "Pupil Free Day due to staff training", "Staff Development Day", "School development days",
                 "Term 4 School Development Day (Pupil Free)"]
    not_suggested = ["No school banking this week", "No school assembly", "No School Uniform Day",
                     "OSHC Pupil Free Day bookings close", "Pupil Free Day program RSVP due",
                     "Pupil Free Day cancelled", "Pupil Free Day vacation care", "Student Free Dress Day",
                     "Pupil Free-Dress Day", "Mufti day", "", nil]

    expect((suggested + not_suggested).select { |title| described_class.suggested_by?(title) }).to eq(suggested)
  end

  it "asks about an event only while its title suggests it and nobody has answered" do
    asked = {
      "added before this feature" => { status: "approved" }, "to review" => { status: "pending" },
      "answered yes" => { no_school: true }, "answered no" => { no_school: false },
      "skipped" => { status: "skipped" }, "another title" => { title: "Mufti day" }
    }.transform_values do |fields|
      described_class.unanswered?({ title: "Pupil Free Day", status: "approved", no_school: nil }.merge(fields))
    end

    expect(asked.select { |_name, asks| asks }.keys).to eq(["added before this feature", "to review"])
  end
end
