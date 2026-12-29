# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/week_plan"

RSpec.describe SchoolBell::WeekPlan do
  # A Tuesday in Term 4, so the seven days end on Monday the 16th.
  let(:today) { Date.new(2026, 11, 10) }
  let(:mia) { { name: "Mia", year_group: "Year 3" } }
  let(:jack) { { name: "Jack", year_group: "Year 1" } }

  def plan(events: [], children: [mia, jack], hidden: [], dates: [], **others)
    family = { year_groups: children.map { |child| child[:year_group] }, today: today }
    rule = SchoolBell::NoSchool.new(events: events + hidden, dates: dates, children: children)
    days_off = SchoolBell::DaysOff.new(rule: rule, events: events, **family)
    described_class.new(events: events, days_off: days_off, routines: [], **family, **others)
  end

  def event(**fields) = { title: "Fete", status: "approved", start_date: "2026-11-12" }.merge(fields)
  def routine(**fields) = { title: "Library", status: "synced", days_of_week: ["WE"] }.merge(fields)

  # "12 event Fete": the day of the month, then only what differs from an added
  # item with no to-do.
  def words(row)
    status = row.status unless row.added?
    [row.date.day, row.kind, row.record[:title], status, row.until_date&.strftime("until %-d"), row.to_do]
      .compact.join(" ")
  end

  def week_of(**) = plan(**).days.flat_map(&:rows).map { |row| words(row) }

  it "puts each event and due date on its day" do
    camp = { title: "Camp", start_date: "2026-11-09", end_date: "2026-11-13" }
    note = { action_required: "Return the note" }
    rows = {
      "today" => [{ start_date: "2026-11-10" }, ["10 event Fete"]],
      "the last of the seven days" => [{ start_date: "2026-11-16" }, ["16 event Fete"]],
      "the day after the week" => [{ start_date: "2026-11-17" }, []],
      "yesterday" => [{ start_date: "2026-11-09" }, []],
      "same last day" => [{ end_date: "2026-11-12" }, ["12 event Fete"]],
      "last day before the first" => [{ end_date: "2026-11-01" }, ["12 event Fete"]],
      "several days" => [{ end_date: "2026-11-14" }, ["12 event Fete until 14"]],
      "past the end of the week" => [{ end_date: "2026-11-20" }, ["12 event Fete until 20"]],
      "under way" => [camp, ["10 event Camp until 13"]],
      "under way and ending today" => [camp.merge(end_date: "2026-11-10"), ["10 event Camp"]],
      "ends at midnight" => [{ start_time: "18:00", end_time: "00:00" }, ["12 event Fete"]],
      "ends at midnight the next day" =>
        [{ end_date: "2026-11-13", start_time: "18:00", end_time: "00:00" }, ["12 event Fete"]],
      "ended at midnight last night" =>
        [{ start_date: "2026-11-09", end_date: "2026-11-10", start_time: "18:00", end_time: "00:00" }, []],
      "all day, with a leftover midnight" =>
        [{ end_date: "2026-11-13", all_day: true, start_time: "18:00", end_time: "00:00" },
         ["12 event Fete until 13"]],
      "undated" => [{ start_date: nil }, []],
      "undated, with a deadline" => [{ start_date: "", deadline: "2026-11-11" }, ["11 due Fete open"]],
      "action on the day" => [note, ["12 event Fete open"]],
      "due on the event's day" => [{ deadline: "2026-11-12" }, ["12 event Fete open"]],
      "due for a later event" =>
        [{ start_date: "2026-12-04", deadline: "2026-11-11" }, ["11 due Fete open"]],
      "due and event in the week" => [{ deadline: "2026-11-11" }, ["11 due Fete open", "12 event Fete"]],
      "the same, ticked" =>
        [{ deadline: "2026-11-11", to_do_done_at: "2026-11-10" }, ["11 due Fete done", "12 event Fete"]],
      "ticked after its due date" =>
        [{ deadline: "2026-11-09", to_do_done_at: "2026-11-10" }, ["12 event Fete done"]],
      "due after the week" => [{ deadline: "2026-11-20" }, ["12 event Fete open"]],
      "due after the event" => [{ start_date: "2026-11-02", deadline: "2026-11-11" }, ["11 due Fete open"]],
      "under way, due today" => [camp.merge(deadline: "2026-11-10"), ["10 event Camp until 13 open"]],
      "under way, due on its last day" =>
        [camp.merge(deadline: "2026-11-13"), ["10 event Camp until 13", "13 due Camp open"]],
      "overdue, ticked in the overdue list" => [{ deadline: "2026-11-09" }, ["12 event Fete"]],
      "to review" => [{ status: "pending" }, ["12 event Fete to_review"]],
      "removed from Google Calendar" => [{ sync_status: "detached" }, ["12 event Fete removed"]],
      "skipped" => [{ status: "skipped", deadline: "2026-11-11" }, []],
      "merged" => [{ status: "merged", deadline: "2026-11-11" }, []],
      "another year" => [{ year_groups: ["Year 6"], deadline: "2026-11-11" }, []]
    }

    expect(rows.transform_values { |fields, _| week_of(events: [event(**fields)]) })
      .to eq(rows.transform_values(&:last))
  end

  it "puts each routine on its weekdays, while it runs and children are at school" do
    rows = {
      "one day" => [{}, ["11 routine Library"]],
      "both ends of the week" => [{ days_of_week: %w[MO tu] }, ["10 routine Library", "16 routine Library"]],
      "no days" => [{ days_of_week: [] }, []],
      "starts later" => [{ start_date: "2026-11-12" }, []],
      "ended" => [{ end_date: "2026-11-10" }, []],
      "ends that day" => [{ end_date: "2026-11-11" }, ["11 routine Library"]],
      "every second week" => [{ repeats: "fortnightly", fortnight_from: "2026-10-26" }, ["11 routine Library"]],
      "the other week" => [{ repeats: "fortnightly", fortnight_from: "2026-11-02" }, []],
      "a week not known" => [{ repeats: "fortnightly" }, []],
      "second Wednesday" => [{ repeats: "monthly", month_week: 2 }, ["11 routine Library"]],
      "first Wednesday" => [{ repeats: "monthly", month_week: 1 }, []],
      "to review" => [{ status: "pending" }, ["11 routine Library to_review"]],
      "removed from Google Calendar" => [{ sync_status: "detached" }, ["11 routine Library removed"]],
      "skipped" => [{ status: "skipped" }, []],
      "another year" => [{ year_groups: ["Year 6"] }, []]
    }

    expect(rows.transform_values { |fields, _| week_of(routines: [routine(**fields)]) })
      .to eq(rows.transform_values(&:last))
  end

  it "shows a routine's label only when it says more than a term" do
    labels = { "Term 4" => nil, " term 4 " => nil, "" => nil, nil => nil,
               "First and third Wednesday" => "First and third Wednesday", "Term 4, Weeks 5 to 10" =>
               "Term 4, Weeks 5 to 10" }

    seen = labels.keys.to_h do |label|
      [label, plan(routines: [routine(effective_label: label)]).days[1].rows.first.label]
    end

    expect(seen).to eq(labels)
  end

  it "orders a day by due, routines, untimed, then timed events" do
    day = { start_date: "2026-11-11" }
    events = [event(title: "Late", start_time: "14:00", **day), event(title: "Early", start_time: "09:00", **day),
              event(title: "Untimed", **day), event(title: "All day", all_day: true, start_time: "08:00", **day),
              event(title: "Note", deadline: "2026-11-11")]

    expect(plan(events: events, routines: [routine]).days[1].rows.map { |row| [row.record[:title], row.timed?] })
      .to eq([["Note", false], ["Library", false], ["All day", false], ["Untimed", false],
              ["Early", true], ["Late", true]])

    # A camp's start time was on its first day, not today.
    under_way = event(start_date: "2026-11-09", end_date: "2026-11-13", start_time: "08:30")
    expect(plan(events: [under_way]).days.first.rows.map(&:timed?)).to eq([false])
  end

  it "says who each item is for" do
    twins = [mia, { name: "Noah", year_group: "Year 3" }]
    rows = {
      "one of two children" => [[mia, jack], ["Years 3-6"], ["Mia"]],
      "every child" => [[mia, jack], ["K-6"], ["Everyone"]],
      "no years named" => [[mia, jack], [], ["Everyone"]],
      "an only child" => [[mia], ["K-6"], ["Mia"]],
      "two children in one year" => [twins, ["Year 3"], ["Everyone"]],
      "two of three children" => [[*twins, jack], ["Year 3"], %w[Mia Noah]],
      "no children saved" => [[], ["Year 3", "Year 4"], ["Year 3", "Year 4"]],
      "no children and no years" => [[], [], ["Everyone"]]
    }

    seen = rows.transform_values do |children, years, _|
      plan(events: [event(year_groups: years)], children: children).days[2].rows.first.who
    end

    expect(seen).to eq(rows.transform_values(&:last))
  end

  it "lists overdue to-dos first due first, for 14 days, with their own Mark done" do
    due = { "Form" => "2026-11-09", "Money" => "2026-10-27", "Too old" => "2026-10-26", "Not yet" => "2026-11-10" }
    events = due.map { |title, deadline| event(title: title, start_date: "2026-12-04", deadline: deadline) }
    events << event(title: "Ticked", deadline: "2026-11-09", to_do_done_at: "2026-11-10")
    events << event(title: "Another year", deadline: "2026-11-09", year_groups: ["Year 6"])
    events << event(title: "Camp", start_date: "2026-11-08", end_date: "2026-11-12", action_required: "Pack a bag")

    expect(plan(events: events).overdue.map { |row| words(row) })
      .to eq(["27 due Money open", "8 due Camp open", "9 due Form open"])
  end

  describe "a quiet week" do
    let(:later) do
      [event(title: "Concert", start_date: "2026-12-04", deadline: "2026-11-20"),
       event(title: "Swimming", start_date: "2026-11-18", status: "pending"),
       event(title: "Assembly", start_date: "2026-11-17", action_required: true),
       event(title: "Reports", start_date: "2026-12-11"), event(title: "Party", start_date: "2026-12-15"),
       event(title: "Photos", start_date: nil), event(title: "Zone", start_date: "2026-11-17", year_groups: ["Year 6"])]
    end

    it "lists the next five events and due dates after the week" do
      expect(plan(events: later).coming_up.map { |row| words(row) })
        .to eq(["17 event Assembly open", "18 event Swimming to_review", "20 due Concert open", "4 event Concert",
                "11 event Reports"])
    end

    it "offers Mark done on only one of an event's rows" do
      events = [event(title: "In the week", deadline: "2026-11-20"),
                event(title: "After it", start_date: "2026-11-21", deadline: "2026-11-11"),
                event(title: "Ticked late", start_date: "2026-11-23", deadline: "2026-11-09",
                      to_do_done_at: "2026-11-10"),
                event(title: "Ticked early", deadline: "2026-11-25", to_do_done_at: "2026-11-10")]
      quiet = plan(events: events)

      expect([*quiet.days.flat_map(&:rows), *quiet.coming_up].map { |row| words(row) })
        .to eq(["11 due After it open", "12 event In the week open", "12 event Ticked early done",
                "20 due In the week", "21 event After it",
                "23 event Ticked late done"])
    end

    it "has fewer than five items, with a daily routine as one and overdue to-dos as none" do
      daily = routine(days_of_week: %w[MO TU WE TH FR])
      both = event(title: "Zoo", deadline: "2026-11-11")
      four = [both, event, event(title: "Overdue", start_date: "2026-12-04", deadline: "2026-11-09")]

      seen = [four, [*four, event(title: "Disco")]].map do |events|
        busy = plan(events: [*events, *later], routines: [daily])
        [busy.quiet?, busy.coming_up.any?]
      end

      expect(seen).to eq([[true, true], [false, false]])
    end
  end

  it "leaves routines out of the holidays and gives the day children go back" do
    weeks = {
      "a normal week" => ["2026-11-10", 5, false, nil],
      "the last week of term" => ["2026-09-24", 2, true, "2026-10-12"],
      "the holidays" => ["2026-12-21", 0, true, "2027-02-03"],
      "the week children go back" => ["2027-02-01", 3, true, "2027-02-03"],
      "the last holiday in the table" => ["#{SchoolBell::TermCalendar::NSW_TERMS.keys.max}-12-23", 0, true, nil],
      "a year outside the table" => ["2099-03-03", 5, false, nil]
    }
    daily = routine(days_of_week: %w[MO TU WE TH FR])

    seen = weeks.transform_values do |iso, *|
      week = plan(routines: [daily], today: Date.iso8601(iso))
      [iso, week.days.sum { |day| day.rows.size }, week.holiday?, week.back_on&.iso8601]
    end

    expect(seen).to eq(weeks)
  end

  it "says nothing is on only for an empty school day, and not during an event listed earlier" do
    weeks = {
      "empty" => [{ start_date: nil }, [10, 11, 12, 13, 16]],
      "one day" => [{ start_date: "2026-11-11" }, [10, 12, 13, 16]],
      "several days" => [{ start_date: "2026-11-11", end_date: "2026-11-12" }, [10, 13, 16]],
      "under way" => [{ start_date: "2026-11-09", end_date: "2026-11-12" }, [13, 16]],
      "over a weekend" => [{ start_date: "2026-11-13", end_date: "2026-11-16" }, [10, 11, 12]],
      "another year" => [{ start_date: "2026-11-11", end_date: "2026-11-12", year_groups: ["Year 6"] },
                         [10, 11, 12, 13, 16]]
    }

    seen = weeks.transform_values do |fields, _|
      [fields, plan(events: [event(**fields)]).days.select(&:nothing_on?).map { |day| day.date.day }]
    end

    expect(seen).to eq(weeks)
  end

  it "counts what the page doesn't list, once for each item in the seven days" do
    two_rows = { deadline: "2026-11-11" }
    after = { start_date: "2026-12-04" }
    six = { year_groups: ["Year 6"] }
    daily = { days_of_week: %w[MO TU WE TH FR] }
    week = plan(
      events: [event, event(status: "pending", **two_rows), event(status: "pending", **after),
               event(sync_status: "detached", **two_rows), event(**six, **two_rows),
               event(status: "pending", **six, **after)],
      routines: [routine, routine(status: "pending", **daily), routine(status: "pending", end_date: "2026-11-01"),
                 routine(sync_status: "detached", **daily), routine(status: "pending", **six, **daily)]
    )
    hidden_events = [event(**two_rows), event(**after), event(**six), event(status: "skipped")]
    hidden_routines = [routine(**daily), routine(end_date: "2026-11-01")]

    expect(week.other_years_count).to eq(2)
    expect(week.review_counts).to eq(events: 2, routines: 2)
    expect(week.left_out_counts).to eq(to_review: 2, removed: 2)
    expect(week.hidden_count(events: hidden_events.map { |record| [record, "fete"] },
                             routines: hidden_routines.map { |record| [record, "library"] })).to eq(2)
    expect(week.days.flat_map(&:printable_rows).map { |row| words(row) })
      .to eq(["11 routine Library", "12 event Fete"])
  end

  describe "days with no school" do
    def off(title = "Pupil Free Day", **) = event(title: title, start_date: "2026-11-13", no_school: true, **)
    def typed(first, last = nil, **) = { start_date: first, end_date: last, label: "Show day", year_groups: [], ** }

    # The rows, with who has the day off where a row says so.
    def rows_off(**)
      plan(**).days.flat_map(&:rows).map { |row| [words(row), row.day_off&.who&.join(", ")].compact }
    end

    it "gives a day one row for its reason, which is the event's own where it has one" do
      rows = {
        "an event" => [{ events: [off] }, [["13 event Pupil Free Day", "Everyone"]]],
        "still to review" => [{ events: [off(status: "pending")] },
                              [["13 event Pupil Free Day to_review", "Everyone"]]],
        "for one child" => [{ events: [off(year_groups: ["Year 3"])] }, [["13 event Pupil Free Day", "Mia"]]],
        "a typed date" => [{ dates: [typed("2026-11-12", "2026-11-13")] },
                           [["12 day_off Show day until 13", "Everyone"]]],
        "both" => [{ events: [off], dates: [typed("2026-11-13")] }, [["13 event Pupil Free Day", "Everyone"]]],
        "an event over a weekend" => [{ events: [off(end_date: "2026-11-16")] },
                                      [["13 event Pupil Free Day until 16", "Everyone"],
                                       ["16 day_off Pupil Free Day", "Everyone"]]],
        "two reasons for two children" =>
          [{ events: [off(year_groups: ["Year 3"])], dates: [typed("2026-11-13", year_groups: ["Year 1"])] },
           [["13 day_off Pupil Free Day and Show day", "Everyone"], ["13 event Pupil Free Day"]]],
        "an event the family's words hide" => [{ hidden: [off("Mass")] }, [["13 day_off No school", "Everyone"]]],
        "two events, one of them hidden" => [{ hidden: [off("Mass")], events: [off] },
                                             [["13 event Pupil Free Day", "Everyone"]]],
        "a typed date and a hidden event" => [{ hidden: [off("Mass")], dates: [typed("2026-11-13")] },
                                              [["13 day_off Show day", "Everyone"]]],
        "nobody has said" => [{ events: [off(no_school: nil)] }, [["13 event Pupil Free Day"]]],
        "over before today" => [{ dates: [typed("2026-11-09")] }, []]
      }

      expect(rows.transform_values { |(setup, _)| rows_off(**setup) }).to eq(rows.transform_values(&:last))
    end

    it "takes routines off the page, unless they also run then or another child has school" do
      wednesday = [typed("2026-11-11")]
      mias = [typed("2026-11-11", year_groups: ["Year 3"])]
      shown = [[{}, wednesday], [{ runs_without_school: true }, wednesday], [{}, mias],
               [{ year_groups: ["Year 3"] }, mias]].map do |changes, dates|
        week_of(routines: [routine(**changes)], dates: dates).include?("11 routine Library")
      end

      expect(shown).to eq([false, true, true, false])
    end

    it "leaves a day off out of Coming up once it is in the list of days off" do
      later = off(start_date: "2026-11-27")
      asked = off("Student Free Day", start_date: "2026-11-30", no_school: nil)
      fete = event(start_date: "2026-11-27")

      expect(plan(events: [later, asked, fete]).coming_up.map { |row| words(row) }).to eq(["27 event Fete"])

      # From a Saturday, the list starts on the Monday.
      weekend = [off(start_date: "2026-11-28", end_date: "2026-11-30"),
                 off("Student Free Day", start_date: "2026-11-28", end_date: "2026-11-30", no_school: nil)]
      weekend.each { |days| expect(plan(events: [days]).coming_up).to eq([]) }
      camp = off("Weekend camp", start_date: "2026-11-28", end_date: "2026-11-29")
      expect(plan(events: [camp], dates: [typed("2026-11-30")]).coming_up.size).to eq(1)

      # The list is full, and its last row is only about the other child.
      dates = %w[18 20 24 26].map { |day| typed("2026-11-#{day}") } + [typed("2026-11-30", year_groups: ["Year 1"])]
      asked = asked.merge(year_groups: ["Year 3"])
      expect(plan(events: [asked], dates: dates).coming_up.map { |row| words(row) })
        .to eq(["30 event Student Free Day"])

      # Its first day is off anyway, so the question is about the second.
      asked = asked.merge(year_groups: [], end_date: "2026-12-01")
      dates[-1] = typed("2026-11-30")
      expect(plan(events: [asked], dates: dates).coming_up.map { |row| words(row) })
        .to eq(["30 event Student Free Day until 1"])
    end
  end
end
