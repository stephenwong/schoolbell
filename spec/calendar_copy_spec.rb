# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/calendar_copy"

RSpec.describe SchoolBell::CalendarCopy do
  let(:today) { Date.new(2027, 2, 8) }
  # Mondays in Term 1. Easter Monday is 29 March.
  let(:routine) do
    { title: "Library", status: "synced", sync_status: "synced", cal_event_id: "c1", days_of_week: ["MO"],
      start_date: "2027-02-08", end_date: "2027-04-09", reminder_time: "07:00", year_groups: [] }
  end

  def rule(*days_off)
    SchoolBell::NoSchool.new(events: days_off.map { |iso| day_off(iso) }, dates: [], children: [])
  end

  def day_off(iso) = { title: "Pupil Free Day", status: "approved", no_school: true, start_date: iso, year_groups: [] }

  # The routine as it is saved once Google has taken it.
  def updated(routine, rule, today: self.today)
    skips = rule.skips_for(routine, today: today)
    routine.merge(calendar_copy: {
                    **routine.slice(:days_of_week, :start_date, :end_date, :reminder_time, :evening_time,
                                    :repeats, :month_week, :fortnight_from),
                    skip_dates: skips.dates.map(&:iso8601), covered_until: skips.covered_until.iso8601
                  })
  end

  def copy(routine, rule, today: self.today) = described_class.new(routine, rule, today: today)

  it "is out of date once the days, dates, time or skipped days differ" do
    before = updated(routine, rule("2027-03-08"))
    seen = {
      "nothing changed" => [{}, "2027-03-08"], "days in another order" => [{ days_of_week: ["MO"] }, "2027-03-08"],
      "new time" => [{ reminder_time: "08:00" }, "2027-03-08"], "new day" => [{ days_of_week: ["TU"] }, "2027-03-08"],
      "new evening time" => [{ evening_time: "20:00" }, "2027-03-08"],
      "no evening reminder" => [{ evening_time: "none" }, "2027-03-08"],
      "the usual evening time" => [{ evening_time: "19:30" }, "2027-03-08"],
      "new first day" => [{ start_date: "2027-02-15" }, "2027-03-08"], "no end" => [{ end_date: nil }, "2027-03-08"],
      "another day off" => [{}, "2027-03-08", "2027-03-15"], "a day off taken back" => [{}],
      "runs without school" => [{ runs_without_school: true }, "2027-03-08"],
      "a day off on another weekday" => [{}, "2027-03-08", "2027-03-16"],
      "skipped" => [{ status: "skipped" }], "back to review" => [{ status: "pending" }],
      "deleted from Google" => [{ sync_status: "detached" }]
    }.transform_values { |(changes, *days_off)| copy(before.merge(changes), rule(*days_off)).out_of_date? }

    expect(seen.select { |_name, out| out }.keys).to eq(
      ["new time", "new day", "new evening time", "no evening reminder", "new first day", "no end", "another day off",
       "a day off taken back", "runs without school"]
    )
  end

  describe "with another pattern" do
    let(:odd) { { repeats: "fortnightly", fortnight_from: "2027-02-08" } }
    let(:even) { odd.merge(fortnight_from: "2027-02-15") }
    let(:first) { { repeats: "monthly", month_week: 1 } }
    let(:last) { first.merge(month_week: -1) }

    # What it was sent with, or nil for one added before copies were saved, and what it is now.
    def seen(sent, now)
      # Its end leaves no day to skip, so only the pattern can differ.
      saved = routine.merge(end_date: "2027-03-22")
      saved = updated(saved.merge(sent), rule) if sent
      found = copy(saved.merge(now), rule)
      [found.out_of_date?, found.resets_single_days?, *found.changes]
    end

    it "is out of date, and says how often it is on now", :aggregate_failures do
      same = [[{}, { repeats: "weekly" }], [nil, { repeats: "weekly", month_week: 3 }], [odd, odd], [first, first],
              [odd, odd.merge(fortnight_from: "2027-02-22")]]
      expect(same.map { |pair| seen(*pair) }).to all(eq([false, false]))

      {
        [{}, odd] => "Now every second Mon", [nil, odd] => "Now every second Mon",
        [odd, { repeats: "weekly" }] => "Now every Mon",
        [odd, even] => "Now on the other week", [{}, first] => "Now the first Mon of the month",
        [nil, last] => "Now the last Mon of the month", [first, last] => "Now the last Mon of the month",
        [{}, { **odd, days_of_week: %w[MO WE] }] => "Now every second Mon and Wed",
        [first, { **first, days_of_week: ["TU"] }] => "New days: Tue"
      }.each { |pair, words| expect(seen(*pair)).to eq([true, true, words]), pair.inspect }
      expect(seen(odd, { **even, days_of_week: ["TU"] }))
        .to eq([true, true, "New days: Tue", "Now on the other week"])
    end

    it "is out of date while its week isn't known, with or without a saved copy" do
      unsettled = [{ repeats: "fortnightly" }, { repeats: "monthly" }]

      found = unsettled.product([nil, {}, odd, first]).map do |now, sent|
        seen(sent, { month_week: nil, fortnight_from: nil, **now }).first(2)
      end
      expect(found).to all(eq([true, true]))
    end
  end

  it "ignores days that have passed, because old events are deleted" do
    before = updated(routine, rule("2027-02-15"))

    expect(copy(before, rule, today: Date.new(2027, 2, 14)).out_of_date?).to be(true)
    expect(copy(before, rule, today: Date.new(2027, 2, 16)).out_of_date?).to be(false)
  end

  it "asks once about a routine added before this was saved, if it has days to skip" do
    kept = [routine, routine.merge(end_date: "2027-03-22")].map { |saved| copy(saved, rule) }

    expect(kept.map(&:out_of_date?)).to eq([true, false])
    expect(kept.map(&:settled?)).to eq([false, false])
  end

  it "asks about a new evening reminder on a routine added before this was saved" do
    # Its end leaves no day to skip, so only the evening reminder can differ.
    older = routine.merge(end_date: "2027-03-22")
    seen = [{}, { evening_time: "19:30" }, { evening_time: "20:00" }, { evening_time: "none" },
            { reminder_time: "08:00" }].map do |changes|
      now = copy(older.merge(changes), rule)
      [now.out_of_date?, now.changes]
    end

    expect(seen).to eq([[false, []], [false, []], [true, ["New evening reminder: 8:00 PM"]],
                        [true, ["No evening reminder"]], [false, []]])
  end

  it "is up to date straight after an update", :aggregate_failures do
    off = { start_date: "2099-06-01", title: "Pupil Free Day", status: "approved", no_school: true, year_groups: [] }
    late_rule = SchoolBell::NoSchool.new(events: [off], dates: [], children: [])
    [
      [routine, rule], [routine.merge(runs_without_school: true), rule("2027-03-08")],
      [routine, rule("2027-02-08")], [routine.merge(end_date: nil), rule], [routine.merge(end_date: nil), late_rule],
      [routine.merge(evening_time: "none"), rule]
    ].each { |saved, days| expect(copy(updated(saved, days), days)).to be_settled }
  end

  it "asks about dates that didn't fit once they are within 12 months" do
    typed = (2027..2030).map { |year| { start_date: "#{year}-05-03", end_date: "#{year}-06-25", year_groups: [] } }
    full = SchoolBell::NoSchool.new(events: [], dates: typed, children: [])
    every_day = routine.merge(days_of_week: %w[MO TU WE TH FR], end_date: nil)
    before = updated(every_day, full)
    covered = Date.iso8601(before[:calendar_copy][:covered_until])

    expect([today, today + 7, covered - 200].map { |date| copy(before, full, today: date).out_of_date? })
      .to eq([false, false, true])
    expect(copy(updated(every_day, full, today: covered - 200), full, today: covered - 200)).to be_settled
  end

  it "asks about a year added to the term table once its days are within 12 months" do
    before = updated(routine.merge(end_date: nil), rule)
    before[:calendar_copy][:covered_until] = "2029-12-31"
    before[:calendar_copy][:skip_dates].reject! { |iso| iso > "2029-12-31" }

    expect([Date.new(2028, 6, 1), Date.new(2029, 2, 1)].map { |date| copy(before, rule, today: date).out_of_date? })
      .to eq([false, true])
  end

  it "says what an update changes", :aggregate_failures do
    before = updated(routine, rule("2027-03-08"))
    changes = {
      [{}, "2027-03-08", "2027-03-15"] => ["Will skip Mon 15 Mar"],
      [{}] => ["Will remind you again on Mon 8 Mar"],
      [{ reminder_time: "08:00" }, "2027-03-08"] => ["New time: 8:00 AM"],
      [{ end_date: "2030-12-31" }, "2027-03-08"] => [
        "New end date: Tue 31 Dec 2030", "Will skip 5 public holidays and the school holidays"
      ],
      [{ start_date: "2027-02-15", end_date: "2027-03-22" }, "2027-03-08"] => [
        "New first day: Mon 15 Feb", "New end date: Mon 22 Mar"
      ],
      [{ days_of_week: %w[WE MO] }, "2027-03-08"] => ["New days: Mon and Wed"],
      [{ reminder_time: "08:00", evening_time: "20:15" }] => [
        "New time: 8:00 AM", "New evening reminder: 8:15 PM", "Will remind you again on Mon 8 Mar"
      ]
    }
    seen = changes.keys.to_h { |key| [key, copy(before.merge(key.first), rule(*key.drop(1))).changes] }

    expect(seen).to eq(changes)
    expect(copy(before.merge(end_date: nil), rule("2027-03-08")).changes.first).to eq("No end date")
    expect(copy(before.merge(reminder_time: "08:00"), rule("2027-03-08")).resets_single_days?).to be(true)
    expect(copy(before.merge(evening_time: "none"), rule).resets_single_days?).to be(false)
  end

  it "doesn't say that a day off which no longer fits is a school day" do
    monday = Date.new(2026, 12, 28)
    every_day = routine.merge(days_of_week: %w[MO TU WE TH FR], start_date: monday.iso8601, end_date: nil)
    before = updated(every_day, rule, today: monday)
    now = rule("2027-02-15", "2027-03-15")

    expect(now.skips_for(every_day, today: monday).dates.size).to eq(SchoolBell::NoSchool::MAX_SKIPS)
    expect(copy(before, now, today: monday).changes).to eq(["Will skip Mon 15 Feb 2027 and Mon 15 Mar 2027"])
  end

  it "takes a missing time as the usual one, as the calendar does" do
    before = updated(routine.merge(reminder_time: nil), rule)

    expect(copy(before.merge(reminder_time: "07:00"), rule)).to be_settled
    expect(copy(before, rule).schedule).to eq("Every Mon · 7:00 AM")
    expect(copy(updated(routine.merge(reminder_time: "08:00"), rule).merge(reminder_time: ""), rule).changes)
      .to eq(["New time: 7:00 AM"])
  end

  it "shortens a long list of days" do
    week = SchoolBell::NoSchool.new(
      events: [], children: [],
      dates: [{ start_date: "2027-02-15", end_date: "2027-03-22", label: "Building work", year_groups: [] }]
    )

    expect(copy(updated(routine, rule), week).changes).to eq(["Will skip 6 days from Mon 15 Feb to Mon 22 Mar"])
  end

  it "has a new version whenever the row would say something else" do
    before = updated(routine, rule)
    versions = [[{}], [{ runs_without_school: true }], [{ reminder_time: "08:00" }], [{}, "2027-03-15"],
                [{ evening_time: "none" }], [{ repeats: "fortnightly" }], [{}]]
               .map { |changes, *off| copy(before.merge(changes), rule(*off)).version }

    expect(versions.uniq.size).to eq(6)
    expect(versions.first).to eq(versions.last)
  end
end
