# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../evals/lib/scorer"

RSpec.describe SchoolBell::Evals::Scorer do
  def item(title, date, kind: "must", **fields)
    { "title" => title, "date" => date, "kind" => kind }.merge(fields.transform_keys(&:to_s))
  end

  def event(title, date, time = nil, **fields)
    { "title" => title, "start_date" => date, "start_time" => time }.merge(fields.transform_keys(&:to_s))
  end

  def score(key, answer)
    described_class.new({ "events" => key }).score({ "events" => answer, "routines" => [] })
  end

  # The kinds of mistake that aren't zero, with how many of each.
  def mistakes(key, answer)
    score(key, answer).slice(:missed, :wrong_dates, :wrong_times, :repeated, :clutter)
                      .transform_values(&:size).reject { |_kind, count| count.zero? }
  end

  it "finds nothing wrong with a right answer, whatever its order" do
    key = [item("Swimming Carnival", "2030-02-14", time: "09:30"), item("Mufti Day", "2030-02-20")]

    expect(mistakes(key, [event("Mufti Day", "2030-02-20"), event("Swimming Carnival", "2030-02-14", "09:30")]))
      .to eq({})
  end

  it "counts a must-have event as missed, but not one that may be left out" do
    key = [item("Swimming Carnival", "2030-02-14"), item("Staff Meeting", "2030-02-15", kind: "clutter"),
           item("Reports Sent", "2030-02-16", kind: "either")]

    expect(mistakes(key, [])).to eq(missed: 1)
    expect(mistakes(key, key.map { |entry| event(entry["title"], entry["date"]) })).to eq(clutter: 1)
  end

  describe "wrong dates" do
    it "sees the right event on the wrong day as one wrong date, not a miss and an extra" do
      key = [item("Swimming Carnival", "2030-02-14"), item("Mufti Day", "2030-02-21")]

      expect(mistakes(key, [event("Swimming Carnival", "2030-02-21"), event("Mufti Day", "2030-02-21")]))
        .to eq(wrong_dates: 1)
    end

    it "sees an event listed on the right day and again on another one" do
      key = [item("Graduation", "2030-12-10"), item("Christmas Concert", "2030-12-12")]

      expect(mistakes(key, [event("Graduation", "2030-12-10"), event("Graduation", "2030-12-12")]))
        .to eq(missed: 1, wrong_dates: 1)
    end

    it "sees an invented event on a day that has nothing on" do
      key = [item("Graduation", "2030-12-10")]

      expect(mistakes(key, [event("Graduation", "2030-12-10"), event("Pyjama Party", "2030-12-20")]))
        .to eq(wrong_dates: 1)
      expect(mistakes(key, [event("Graduation", "2030-12-10"), event("Pyjama Party", "2030-12-10")]))
        .to eq(clutter: 1)
    end

    it "isn't confused by an event that repeats on many days" do
      key = %w[03 10 17].map { |day| item("School Assembly", "2030-06-#{day}", time: "14:15") }
      answer = %w[03 10 17 10].map { |day| event("School Assembly", "2030-06-#{day}", "14:15") }

      expect(mistakes(key, answer)).to eq(repeated: 1)
    end

    it "sees a service with another day's name" do
      key = [item("Christmas Day Mass", "2030-12-25", time: "09:00"),
             item("Boxing Day Mass", "2030-12-26", time: "09:00")]

      expect(mistakes(key, [event("Christmas Day Mass", "2030-12-25", "09:00"),
                            event("Boxing Day Mass", "2030-12-25", "09:00")])).to eq(wrong_dates: 1)
    end
  end

  describe "services at two churches at the same time" do
    let(:key) do
      [item("Christmas Eve Mass", "2030-12-24", time: "17:00", place: "St Aidan's Church"),
       item("Christmas Eve Mass", "2030-12-24", time: "17:00", place: "All Saints Church"),
       item("Christmas Eve Mass", "2030-12-24", time: "18:30", place: "All Saints Church")]
    end

    it "pairs each by its place, whether that is in the title or the location" do
      answer = [event("Christmas Eve Mass", "2030-12-24", "18:30", location: "All Saints Church"),
                event("Christmas Eve Mass - All Saints Church", "2030-12-24", "17:00"),
                event("Christmas Eve Mass", "2030-12-24", "17:00", location: "St Aidan's Church")]

      expect(mistakes(key, answer)).to eq({})
      expect(mistakes(key, answer.first(2))).to eq(missed: 1)
    end

    it "names the one with the wrong time" do
      answer = [event("Christmas Eve Mass", "2030-12-24", "17:00", location: "St Aidan's Church"),
                event("Christmas Eve Mass", "2030-12-24", "17:00", location: "All Saints Church"),
                event("Christmas Eve Mass", "2030-12-24", "18:00", location: "All Saints Church")]

      expect(mistakes(key, answer)).to eq(wrong_times: 1)
    end
  end

  describe "an event with another right date" do
    let(:key) do
      after_midnight = [{ "date" => "2030-12-25", "time" => "00:00" }, { "end" => "2030-12-25" }]
      [item("Midnight Mass", "2030-12-24", time: "23:30", also: ["Midnight Mass with Carols"], or: after_midnight),
       item("Christmas Day Mass", "2030-12-25", time: "09:00")]
    end
    let(:christmas_day) { event("Christmas Day Mass", "2030-12-25", "09:00") }

    it "accepts either date, both, or one event that runs past midnight" do
      carols = event("Midnight Mass with Carols", "2030-12-24", "23:30")
      mass = event("Midnight Mass", "2030-12-25", "00:00")

      expect(mistakes(key, [carols, christmas_day])).to eq({})
      expect(mistakes(key, [mass, christmas_day])).to eq({})
      expect(mistakes(key, [carols, mass, christmas_day])).to eq(repeated: 1)
      expect(mistakes(key, [carols.merge("end_date" => "2030-12-25"), christmas_day])).to eq({})
    end

    it "accepts the other date only with its own time" do
      ["23:30", nil].each do |time|
        expect(mistakes(key, [event("Midnight Mass", "2030-12-25", time), christmas_day])).to eq(wrong_dates: 1)
      end
    end
  end

  describe "an event that lasts several days" do
    let(:key) do
      [item("Year 5 Camp", "2030-09-10", end: "2030-09-12", due: "2030-09-05"), item("Book Fair", "2030-09-11")]
    end
    let(:fair) { event("Book Fair", "2030-09-11") }

    def camp(start, last = nil, due = nil)
      [event("Year 5 Camp", start, end_date: last, deadline: due), fair]
    end

    it "checks the last day and the due date" do
      expect(mistakes(key, camp("2030-09-10", "2030-09-12", "2030-09-05"))).to eq({})
      expect(mistakes(key, camp("2030-09-10", "2030-09-13"))).to eq(wrong_dates: 1)
      expect(mistakes(key, camp("2030-09-10", "2030-09-12", "2030-09-06"))).to eq(wrong_dates: 1)
      expect(mistakes(key, camp("2030-09-10", "2030-09-12", "2030-09-10"))).to eq(wrong_dates: 1)
    end

    it "counts a missing last day like a wrong time" do
      expect(mistakes(key, camp("2030-09-10"))).to eq(wrong_times: 1)
      expect(mistakes(key, camp("2030-09-10", "2030-09-10"))).to eq(wrong_times: 1)
    end

    it "accepts one entry a day, but not only a later day" do
      days = %w[10 11 12].map { |day| event("Year 5 Camp", "2030-09-#{day}") }

      expect(mistakes(key, [*days, fair])).to eq(repeated: 2)
      expect(mistakes(key, [*days.first(2), fair])).to eq(repeated: 1, wrong_times: 1)
      expect(mistakes(key, [days[1], fair])).to eq(wrong_dates: 1)
    end

    it "accepts an extra entry for one of its days, but not another event's" do
      speeches = [item("Leader Speeches Year 5", "2030-11-17", end: "2030-11-20"),
                  item("School Captain Speeches", "2030-11-25")]
      right = [event("Leader Speeches Year 5", "2030-11-17", end_date: "2030-11-20"),
               event("School Captain Speeches", "2030-11-25")]

      expect(mistakes(speeches, [*right, event("Year 5 Leader Speeches", "2030-11-20")])).to eq(repeated: 1)
      expect(mistakes(speeches, [right.first, event("School Captain Speeches", "2030-11-20")])).to eq(wrong_dates: 1)
    end
  end

  it "ignores a last day or due date that only repeats the event's own day" do
    key = [item("Mufti Day", "2030-02-20")]

    expect(mistakes(key, [event("Mufti Day", "2030-02-20", end_date: "2030-02-20", deadline: "2030-02-20")])).to eq({})
    expect(mistakes(key, [event("Mufti Day", "2030-02-20", deadline: "2030-02-18")])).to eq(wrong_dates: 1)
  end

  it "counts a wrong, missing or invented start time once for each event" do
    key = [item("Assembly", "2030-02-20", time: %w[14:15 14:30]), item("Mufti Day", "2030-02-21")]

    expect(mistakes(key, [event("Assembly", "2030-02-20", "14:30"), event("Mufti Day", "2030-02-21")])).to eq({})
    expect(mistakes(key, [event("Assembly", "2030-02-20"), event("Mufti Day", "2030-02-21", "09:00")]))
      .to eq(wrong_times: 2)
    expect(mistakes(key, [event("Assembly", "2030-02-20", "14:30"), event("Assembly", "2030-02-20", "09:00"),
                          event("Assembly", "2030-02-20"), event("Mufti Day", "2030-02-21")]))
      .to eq(wrong_times: 1, repeated: 2)
  end

  it "counts wrong times only on must-have events" do
    key = [item("Staff Meeting", "2030-02-20", kind: "either", time: "09:00")]

    expect(mistakes(key, [event("Staff Meeting", "2030-02-20", "10:00")])).to eq({})
  end

  it "lists a wrong place, but not a missing one" do
    key = [item("Christmas Eve Mass", "2030-12-24", time: "17:00", place: "All Saints Church")]
    { "St Aidan's Church" => ["2030-12-24 17:00 Christmas Eve Mass: at St Aidan's Church, but the key has " \
                              "All Saints Church"],
      "All Saints Church, Wattle Grove" => [], "All Saints" => [], nil => [] }.each do |place, lines|
      answer = [event("Christmas Eve Mass", "2030-12-24", "17:00", location: place)]
      expect(score(key, answer)[:wrong_places]).to eq(lines)
    end
  end

  it "compares places by the words that set them apart" do
    { ["St Aidan's Church", "St Joseph's Church"] => 1, ["School Hall", "School"] => 0,
      ["St Aidan's Church", "the church"] => 0 }.each do |(own, given), count|
      key = [item("Open Day", "2030-03-01", place: own)]
      expect(score(key, [event("Open Day", "2030-03-01", location: given)])[:wrong_places].size).to eq(count)
    end
  end

  it "accepts the other titles in the key" do
    key = [item("Pupil Free Day", "2030-04-29", also: ["Staff Development Day"])]

    expect(mistakes(key, [event("Staff Development Day (no school)", "2030-04-29")])).to eq({})
  end

  describe "one entry for two things on the same day" do
    it "counts both when the title names both" do
      key = [item("End of Year Presentation", "2030-12-17"), item("Last Day of School", "2030-12-17")]

      expect(mistakes(key, [event("End of Year Presentation - Last Day of School", "2030-12-17")])).to eq({})
      expect(mistakes(key, [event("End of Year Presentation", "2030-12-17")])).to eq(missed: 1)
    end

    it "doesn't let one service stand for another at a different church or time" do
      key = [item("Christmas Eve Mass", "2030-12-24", time: "17:00", place: "St Aidan's Church"),
             item("Christmas Eve Mass", "2030-12-24", time: "17:00", place: "All Saints Church"),
             item("Christmas Eve Mass", "2030-12-24", time: "21:00", place: "St Aidan's Church")]

      expect(mistakes(key, [event("Christmas Eve Mass", "2030-12-24", "17:00", location: "St Aidan's Church")]))
        .to eq(missed: 2)
    end
  end

  it "doesn't mind how routines are grouped, or how a year is written" do
    key = { "events" => [], "routines" => [{ "title" => "Sport", "years" => ["Kindergarten"], "days" => ["TH"] },
                                           { "title" => "Sport", "years" => ["Year 6"], "days" => ["TH"] }] }
    answer = { "events" => [], "routines" => [
      { "title" => "Sport Day", "year_groups" => ["Kinder", "Year 6"], "days_of_week" => ["TH"] }
    ] }

    expect(described_class.new(key).score(answer)[:routines]).to eq([])
  end

  it "lists routines whose days or years differ" do
    key = { "events" => [], "routines" => [{ "title" => "Sports Day", "years" => ["Year 1"], "days" => %w[TU FR] },
                                           { "title" => "Library", "years" => ["Year 2"], "days" => ["MO"] }] }
    answer = { "events" => [], "routines" => [
      { "title" => "Year 1 Sport", "year_groups" => ["Year 1"], "days_of_week" => %w[FR TU] },
      { "title" => "Library", "year_groups" => ["Year 2"], "days_of_week" => ["WE"] }
    ] }

    expect(described_class.new(key).score(answer)[:routines])
      .to eq(["Missing: Year 2 on MO (Library)", "Extra: Year 2 on WE (Library)"])
  end

  it "refuses a key with a mistake in it" do
    [item("Mufti Day", "2030-02-31"), item("Mufti Day", "2030-02-20", kind: "maybe"), item("", "2030-02-20"),
     item("Mufti Day", "2030-02-20", time: "9am"), item("Mufti Day", "2030-02-20", tme: "09:00")].each do |entry|
      expect { described_class.new({ "events" => [entry] }) }.to raise_error(ArgumentError), entry.to_s
    end
  end

  describe "what to bring or wear" do
    let(:key) do
      [item("Harmony Day", "2030-03-20", bring: ["orange"]), item("Mission Day", "2030-04-11", bring: ["coin"]),
       item("Last Day of Term 1", "2030-04-11"), item("Book Fair", "2030-05-02")]
    end

    def notes(*events)
      score(key, events).slice(:unstated_notes, :missed_notes).transform_values(&:size)
    end

    def noted(title, date, note) = event(title, date, "prep_notes" => note)

    it "passes a note on a repeat or a combined event, and counts a lost one on its own line" do
      expect(notes(event("Harmony Day", "2030-03-20"), noted("Harmony Day", "2030-03-20", "Wear Orange"),
                   noted("Mission Day - Last Day of Term 1", "2030-04-11", "A gold coin"),
                   event("Book Fair", "2030-05-02"))).to eq(unstated_notes: 0, missed_notes: 0)
      result = score(key, key.map { |entry| event(entry["title"], entry["date"]) })
      expect(result.values_at(:missed_notes, :missed)).to eq([["2030-03-20 Harmony Day", "2030-04-11 Mission Day"], []])
    end

    it "fails a note where nothing is stated, and lists every note and idea to be read" do
      result = score(key, [noted("Harmony Day", "2030-03-20", "Wear orange, bring a hat"),
                           noted("Book Fair", "2030-05-02", "Money"), noted("Movie Night", "2030-03-20", "Pyjamas"),
                           event("Mission Day", "2030-04-11", "prep_idea" => "Coins")])

      expect(result[:unstated_notes]).to eq(["2030-05-02 Book Fair: Money"])
      expect(result[:notes]).to eq(["2030-03-20 Harmony Day: Wear orange, bring a hat (key: orange)",
                                    "2030-05-02 Book Fair: Money (key: nothing stated)",
                                    "2030-03-20 Movie Night: Pyjamas (not in the key)"])
      expect(result[:ideas]).to eq(["2030-04-11 Mission Day: Coins"])
    end
  end
end
