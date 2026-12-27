# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/days_off"

RSpec.describe SchoolBell::DaysOff do
  # A Tuesday in Term 2. The King's Birthday is Monday 14 June, and children go
  # back for Term 3 on Tuesday 20 July.
  let(:today) { Date.new(2027, 6, 1) }
  let(:mia) { { name: "Mia", year_group: "Year 3" } }
  let(:jack) { { name: "Jack", year_group: "Year 1" } }

  before { allow(Time).to receive(:now).and_return(Time.new(2027, 6, 1, 9)) }

  def days_off(events: [], dates: [], hidden: [], children: [mia, jack], **others)
    rule = SchoolBell::NoSchool.new(events: events + hidden, dates: dates, children: children)
    years = children.map { |child| child[:year_group] }
    described_class.new(rule: rule, events: events, year_groups: years, today: today, **others)
  end

  def event(title = "Pupil Free Day", first = "2027-06-11", last = nil, **)
    { title: title, status: "approved", no_school: true, start_date: first, end_date: last, year_groups: [], ** }
  end

  def typed(first, last = nil, label: "Show day", years: [])
    { start_date: first, end_date: last, label: label, year_groups: years }
  end

  # "11 Jun-12 Jun Pupil Free Day (Everyone)", with "?" for one that nobody has answered.
  def words(run)
    days = [run.first, run.last].uniq.map { |date| date.strftime("%-d %b") }.join("-")
    "#{days} #{run.label}#{"?" if run.unanswered} (#{run.who.join(", ")})"
  end

  def coming_up(**) = days_off(**).coming_up.map { |run| words(run) }

  it "lists days off after this week and within eight weeks, one row for each run" do
    kings = "14 Jun King's Birthday (Everyone)"
    lists = {
      "only the public holiday" => [{}, [kings]],
      "an event" => [{ events: [event] }, ["11 Jun Pupil Free Day (Everyone)", kings]],
      "for one child" => [{ events: [event(year_groups: ["Year 3"])] }, ["11 Jun Pupil Free Day (Mia)", kings]],
      "for nobody here" => [{ events: [event(year_groups: ["Year 6"])] }, [kings]],
      "over a weekend" => [{ dates: [typed("2027-06-10", "2027-06-15")] },
                           ["10 Jun-11 Jun Show day (Everyone)", "14 Jun-15 Jun Show day (Everyone)"]],
      "different reasons in a row" => [{ events: [event], dates: [typed("2027-06-10")] },
                                       ["10 Jun Show day (Everyone)", "11 Jun Pupil Free Day (Everyone)", kings]],
      "different reasons on one day" =>
        [{ events: [event("Camp", year_groups: ["Year 3"])], dates: [typed("2027-06-11", years: ["Year 1"])] },
         ["11 Jun Camp and Show day (Everyone)", kings]],
      "a newsletter's public holiday" => [{ events: [event("Public Holiday", "2027-06-14")] },
                                          ["14 Jun Public Holiday (Everyone)"]],
      "the last day of the seven" => [{ dates: [typed("2027-06-07")] }, [kings]],
      "the day after" => [{ dates: [typed("2027-06-08")] }, ["8 Jun Show day (Everyone)", kings]],
      "it runs into the list" => [{ dates: [typed("2027-06-07", "2027-06-09")] }, [kings]],
      "a holiday weekday" => [{ events: [event("Pupil Free Day", "2027-07-19")] },
                              [kings, "19 Jul Pupil Free Day (Everyone)"]],
      "eight weeks away" => [{ dates: [typed("2027-07-27")] }, [kings, "27 Jul Show day (Everyone)"]],
      "a day later" => [{ dates: [typed("2027-07-28")] }, [kings]],
      "hidden by the family's words" => [{ hidden: [event("Mass Day")] }, ["11 Jun  (Everyone)", kings]],
      "six" => [{ dates: %w[08 09 10 11 16].map { |day| typed("2027-06-#{day}", label: day) } },
                ["8 Jun 08 (Everyone)", "9 Jun 09 (Everyone)", "10 Jun 10 (Everyone)", "11 Jun 11 (Everyone)", kings]]
    }

    expect(lists.transform_values { |(setup, _)| coming_up(**setup) }).to eq(lists.transform_values(&:last))
  end

  it "leaves out ordinary holidays and the public holidays in them" do
    expect(coming_up(today: Date.new(2027, 3, 31))).to eq([])
  end

  it "asks about a title that suggests a day off, until that day is known to be one" do
    asked = event(no_school: nil, status: "pending")
    lists = [{ events: [asked] }, { events: [asked.merge(year_groups: ["Year 6"])] }, { events: [asked, event] },
             { events: [asked.merge(start_date: "2027-06-14")] }, { events: [asked.merge(start_date: "2027-07-19")] },
             { events: [asked.merge(no_school: false)] }, { hidden: [asked] }]
            .map { |setup| coming_up(**setup) - ["14 Jun King's Birthday (Everyone)"] }

    expect(lists).to eq([["11 Jun Pupil Free Day? (Everyone)"], [], ["11 Jun Pupil Free Day (Everyone)"], [],
                         ["19 Jul Pupil Free Day? (Everyone)"], [], []])
    anzac_day = event("Public Holiday", "2027-04-26", no_school: nil)
    expect(coming_up(today: Date.new(2027, 3, 31), events: [anzac_day])).to eq([])
  end

  it "keeps the days in this week apart, each with its first day" do
    week = days_off(events: [event("Camp", "2027-05-31", "2027-06-02")], dates: [typed("2027-06-07", "2027-06-09")])

    expect(week.this_week.map { |run| words(run) })
      .to eq(["31 May-2 Jun Camp (Everyone)", "7 Jun-9 Jun Show day (Everyone)"])
    expect(days_off(today: Date.new(2027, 7, 13)).this_week).to eq([])
  end

  describe "the reminder to arrange care" do
    def remind_on(first, now)
      allow(Time).to receive(:now).and_return(now)
      off = days_off(dates: [typed(first)])
      (off.this_week + off.coming_up).find { |run| run.first.iso8601 == first }.remind_on&.iso8601
    end

    it "is two weeks before, or the next evening if that has passed, and never on the day" do
      morning, evening = [[9, 0], [19, 30]].map { |clock| Time.new(2027, 6, 1, *clock) }
      times = { ["2027-06-16", morning] => "2027-06-02", ["2027-06-15", morning] => "2027-06-01",
                ["2027-06-15", evening] => "2027-06-02", ["2027-06-04", morning] => "2027-06-01",
                ["2027-06-02", morning] => "2027-06-01", ["2027-06-02", evening] => nil,
                ["2027-06-01", morning] => nil }

      expect(times.keys.to_h { |key| [key, remind_on(*key)] }).to eq(times)
    end

    it "isn't offered while nobody has said whether there is school" do
      run = days_off(events: [event(no_school: nil)]).coming_up.first

      expect([run.unanswered, run.remind_on]).to eq([true, nil])
    end

    it "stays with its day, or in a list of its own once that day has no row", :aggregate_failures do
      saved = ->(*days) { days.to_h { |iso| [iso, { event_id: "care-#{iso}", remind_on: "2027-05-28" }] } }
      off = days_off(events: [event("Pupil Free Day", "2027-06-10", "2027-06-11")],
                     reminders: saved["2027-05-31", "2027-06-10", "2027-06-11", "2027-06-16", "2027-06-14",
                                      "2027-07-19"])

      expect(off.coming_up.map { |run| run.reminder&.fetch(:event_id) }).to eq(%w[care-2027-06-10 care-2027-06-14])
      expect(off.other_reminders.map { |other| [other.date.iso8601, other.school] })
        .to eq([["2027-06-11", false], ["2027-06-16", true], ["2027-07-19", false]])
    end

    it "stays in that list while only an unanswered event starts on its day" do
      off = days_off(events: [event(no_school: nil)],
                     reminders: { "2027-06-11" => { event_id: "care-1", remind_on: "2027-05-28" } })

      expect(off.coming_up.first.unanswered).to be(true)
      expect(off.other_reminders.map { |other| other.date.iso8601 }).to eq(["2027-06-11"])
    end

    it "writes what the calendar entry says" do
      setups = { "one child" => { events: [event(year_groups: ["Year 3"])] },
                 "both" => { dates: [typed("2027-06-10", "2027-06-11", label: nil)] },
                 "no children saved" => { events: [event], children: [] } }

      expect(setups.transform_values { |setup| days_off(**setup).coming_up.first.care_title }).to eq(
        "one child" => "Arrange care: Pupil Free Day, Fri 11 June (Mia)",
        "both" => "Arrange care: No school, Thu 10 June to Fri 11 June (Mia, Jack)",
        "no children saved" => "Arrange care: Pupil Free Day, Fri 11 June"
      )
    end
  end
end
