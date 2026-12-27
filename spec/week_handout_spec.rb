# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/week_handout"

# What leaves the page, on paper or in a message (BL-036).
RSpec.describe SchoolBell::WeekHandout do
  # A Tuesday in Term 4.
  let(:today) { Date.new(2026, 11, 3) }
  let(:mia) { { name: "Mia", year_group: "Year 3" } }
  let(:jack) { { name: "Jack", year_group: "Year 5" } }

  def handout(events: [], routines: [], dates: [], today: self.today)
    family = { year_groups: ["Year 3", "Year 5"], today: today }
    rule = SchoolBell::NoSchool.new(events: events, dates: dates, children: [mia, jack])
    days_off = SchoolBell::DaysOff.new(rule: rule, events: events, **family)
    week = SchoolBell::WeekPlan.new(events: events, routines: routines, days_off: days_off, **family)
    described_class.new(week, today: today)
  end

  def event(**fields) = { title: "Fete", status: "approved", start_date: "2026-11-05", all_day: true }.merge(fields)
  def routine(**fields) = { title: "Library", status: "synced", days_of_week: ["TU"] }.merge(fields)

  # The lines about the one event, without its title.
  def lines_for(**fields)
    handout(events: [event(**fields)]).days.flat_map(&:items).flat_map { |item| [*item.facts, *item.notes] }
  end

  it "writes the week out as plain text" do
    events = [
      event(title: "Camp", start_date: "2026-11-02", end_date: "2026-11-05", year_groups: ["Year 5"],
            location: "Lakeside"),
      event(title: "Zoo", start_date: "2026-11-19", deadline: "2026-11-06", action_required: "Return the note",
            year_groups: ["Year 3"]),
      event(title: "Sports\n  Day", start_date: "2026-11-06", all_day: false, start_time: "09:00", end_time: "14:30",
            prep_idea: "Hat", prep_idea_used: true, source_quote: "A quote")
    ]
    routines = [routine(effective_label: "First and third Tuesday", year_groups: ["Year 3"])]

    expect(handout(events: events, routines: routines).text).to eq(<<~TEXT)
      This week, 3–9 Nov 2026

      Tuesday 3 Nov
      - Library (Mia): First and third Tuesday
      - Camp (Jack): On now until Thu 5 Nov, Lakeside

      Friday 6 Nov
      - Zoo (Mia): Event on Thu 19 Nov
        Due: Return the note
      - Sports Day (Everyone): 9:00 AM – 2:30 PM
        Bring / wear (AI-generated, not from the newsletter): Hat

      Monday 9 Nov
      Nothing on

      Made on Tuesday 3 Nov 2026
    TEXT
  end

  it "leaves out whatever isn't added, and only counts it" do
    detached = { sync_status: "detached" }
    events = [
      event(title: "To check", status: "pending", deadline: "2026-11-04"),
      event(title: "To check too", status: "pending", start_date: "2026-11-05"),
      event(title: "Deleted", start_date: "2026-11-06", **detached),
      event(title: "Late form", start_date: "2026-12-01", deadline: "2026-11-01", action_required: true),
      event(title: "Later on", start_date: "2026-11-20"),
      event(title: "Older years", start_date: "2026-11-09", year_groups: ["Year 6"]),
      event(title: "Not used", start_date: "2026-11-09", prep_idea: "Coins")
    ]
    seen = handout(events: events, routines: [routine(status: "pending")])

    # No Tuesday to Friday, because "Nothing on" would be wrong there.
    expect(seen.text).to eq(<<~TEXT)
      This week, 3–9 Nov 2026

      Monday 9 Nov
      - Not used (Everyone): All day

      3 items still to review aren't shown.
      1 item removed from Google Calendar isn't shown.
      Made on Tuesday 3 Nov 2026
    TEXT
  end

  it "says which days have no school, but not the title of one that isn't in the calendar" do
    days = [event(title: "Pupil Free Day", start_date: "2026-11-04", no_school: true, year_groups: ["Year 3"]),
            event(title: "Staff day", start_date: "2026-11-05", no_school: true, status: "pending"),
            event(title: "Student Free Day", start_date: "2026-11-09")]
    typed = [{ start_date: "2026-11-06", end_date: "2026-11-06", label: "Show day", year_groups: [] }]

    expect(handout(events: days, dates: typed).text).to include(<<~TEXT)
      Wednesday 4 Nov
      - Pupil Free Day (Mia): All day, No school

      Thursday 5 Nov
      - No school (Everyone)

      Friday 6 Nov
      - No school (Everyone): Show day

      Monday 9 Nov
      - Student Free Day (Everyone): All day

      1 item still to review isn't shown.
    TEXT
  end

  it "leaves that title out of a second row for the day too" do
    show_day = [{ start_date: "2026-11-06", label: "Show day", year_groups: ["Year 5"] }]
    seen = [{ status: "pending" }, { sync_status: "detached" }, {}].map do |state|
      long = event(title: "Staff days", start_date: "2026-11-05", end_date: "2026-11-09", no_school: true, **state)
      one_child = event(title: "Year 3 camp", start_date: "2026-11-06", no_school: true, year_groups: ["Year 3"],
                        **state)
      [handout(events: [long]), handout(events: [one_child], dates: show_day)].map do |sheet|
        sheet.text.lines(chomp: true).grep(/\A- No school/)
      end
    end

    not_in_calendar = ["- No school (Everyone)", "- No school (Everyone): Show day"]
    expect(seen.map { |lines| lines.map(&:last) })
      .to eq([not_in_calendar, not_in_calendar,
              ["- No school (Everyone): Staff days", "- No school (Everyone): Year 3 camp and Show day"]])
  end

  it "says so when there is nothing to list" do
    empty = "No events or routines have been added for these days."
    holidays = Date.new(2026, 12, 29)
    pending = event(status: "pending", start_date: "2026-12-30")

    expect([[], [pending]].map { |events| handout(events: events, today: holidays).empty_note }).to eq([empty, empty])
    expect(handout(today: holidays).text).to include("\n\n#{empty}\n\n")
    expect(handout.empty_note).to be_nil
  end

  it "has no links, and marks a to-do that is done" do
    link = "https://school.example.edu.au/pay?id=1"
    rows = {
      "a link for a place" => [{ location: link }, ["All day"]],
      "a place with a link" => [{ location: "Online: #{link}" }, ["All day", "Online: (link not shown)"]],
      "a link in the wording" => [{ action_required: "Pay at #{link}, then sign" },
                                  ["All day", "Action: Pay at (link not shown), then sign"]],
      "a link to bring" => [{ prep_notes: "See WWW.example.edu.au/list." },
                            ["All day", "Bring / wear: See (link not shown)."]],
      "a bare address" => [{ location: "school.example.edu.au/pay", action_required: "Book at forms.example.com." },
                           ["All day", "Action: Book at (link not shown)."]],
      "not a link" => [{ location: "Hall.Bring a hat", action_required: "Email a@school.example.edu.au, 9.30am/10am" },
                       ["All day", "Hall.Bring a hat", "Action: Email a@school.example.edu.au, 9.30am/10am"]],
      "other bare addresses" => [{ location: "qkr.app/x, example.co.nz and example.com?id=1",
                                   action_required: "Pay at school.example.edu.au:8080/pay" },
                                 ["All day", "(link not shown), (link not shown) and (link not shown)",
                                  "Action: Pay at (link not shown)"]],
      "a missing space" => [{ location: "Meet Mr.Io, hat.Bring/wear" }, ["All day", "Meet Mr.Io, hat.Bring/wear"]],
      "several days, with only a finish time" => [{ all_day: false, end_date: "2026-11-07", end_time: "15:00" },
                                                  ["Time TBC until Sat 7 Nov"]],
      "due after the week" => [{ action_required: "Pay $5", deadline: "2026-11-20" },
                               ["All day", "Action, due Fri 20 Nov: Pay $5"]],
      "due after the week, with no wording" => [{ deadline: "2026-11-20" }, ["All day", "Action due Fri 20 Nov"]],
      "done" => [{ action_required: "Pay $5", to_do_done_at: "2026-11-02" }, ["All day", "Action: Pay $5 (done)"]],
      "done, with no wording" => [{ action_required: true, to_do_done_at: "2026-11-02" }, ["All day", "To-do (done)"]],
      "nothing said" => [{ action_required: true }, ["All day", "Action needed"]]
    }

    expect(rows.transform_values { |fields, _| lines_for(**fields) }).to eq(rows.transform_values(&:last))
    expect(handout(events: [event(title: "Quiz #{link}")]).text).to include("- Quiz (link not shown) (Everyone)")
  end
end
