# frozen_string_literal: true

require "spec_helper"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/fake_firestore"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../../lib/store/routine_store"

RSpec.describe SchoolBell::Dedup::DuplicateMatcher, "routines like a saved one" do
  include_context "duplicate matcher fixtures"

  def routine(title, years, days)
    { "title" => title, "year_groups" => years, "days_of_week" => days }
  end

  def saved(title, years, days)
    [{ fingerprint: "fp-saved", title: title, year_groups: years, days_of_week: days, status: "synced" }]
  end

  # What each routine does: [the routine it is saved as, its days].
  def match(routines, existing, with: fallback_matcher)
    run_matcher(with, routines: routines, existing_routines: existing)[:routines].map do |entry|
      own_id = SchoolBell::Dedup::Deduper.routine_fingerprint(entry[:routine])
      [entry[:fingerprint] == own_id ? :own : entry[:fingerprint], entry[:routine]["days_of_week"]]
    end
  end

  # Saves one newsletter after another, so that every routine has its real ID.
  def saved_after(*newsletters)
    store = SchoolBell::Store::RoutineStore.new(client: FakeFirestore::Client.new({}), prefix: "test_")
    newsletters.each do |routines|
      run_matcher(fallback_matcher, routines: routines, existing_routines: store.list)[:routines]
        .each { |entry| store.upsert(entry[:fingerprint], entry[:routine]) }
    end
    store.list.map { |routine| routine.values_at(:year_groups, :days_of_week) }
  end

  # The AI picks the first saved routine it is offered, every time.
  before do
    allow(decisions_client).to receive(:decide) do |questions:, **|
      questions.transform_values do |question|
        next { "noul" => 0.95 } if question[:type] == "noul"

        { "choice" => question[:criteria].keys.first, "confidence" => 0.95 }
      end
    end
  end

  it "keeps two groups that go on different days as two routines" do
    two_groups = [routine("Sport Uniform", ["Years 3-4"], %w[TU FR]),
                  routine("Sport Uniform", ["Years 5-6"], %w[WE FR])]

    expect(match(two_groups, saved("Sport Uniform", ["Years 3-6"], ["FR"])))
      .to eq([[:own, %w[TU FR]], [:own, %w[WE FR]]])
    expect(match([two_groups.first, routine("Sport Uniform", ["Years 3-6"], ["FR"])],
                 saved("Sport Uniform", ["Year 3"], ["FR"])))
      .to eq([["fp-saved", %w[TU FR]], [:own, ["FR"]]])
  end

  it "doesn't drop the other days when a mention covers only some of the years" do
    expect(match([routine("Sport Uniform", ["Year 4"], ["FR"])], saved("Sport Uniform", ["Years 3-4"], %w[TU FR])))
      .to eq([["fp-saved", []]])
  end

  it "gives those years their own routine when the same newsletter changes everyone else's days" do
    changed = [routine("Library Day", ["Year 3"], ["TU"]), routine("Library Day", [], ["MO"])]

    expect(match(changed, saved("Library Day", [], %w[MO TU]), with: matcher))
      .to eq([[:own, ["TU"]], ["fp-saved", ["MO"]]])
  end

  it "keeps those days when the saved routine was first saved for those years" do
    first = routine("Library Day", ["Year 3"], ["MO"])
    both = [first, routine("Library Day", [], ["TU"])]

    expect(saved_after([first], [routine("Library Day", [], %w[MO TU])], both, both))
      .to contain_exactly([["Year 3"], ["MO"]], [[], ["TU"]])
  end

  it "keeps one year's own days beside the days for everyone, in either order" do
    [["K-6"], []].each do |everyone|
      lists = [routine("Sport Uniform", ["Year 3"], ["TU"]), routine("Sport Uniform", everyone, ["FR"])]
      expected = [["fp-saved", ["TU"]], [:own, ["FR"]]]

      expect(match(lists, saved("Sport Uniform", ["Year 3"], %w[TU FR]))).to eq(expected)
      expect(match(lists.reverse, saved("Sport Uniform", ["Year 3"], %w[TU FR]))).to eq(expected.reverse)
    end
  end

  it "keeps a group's days to that group after a newsletter gave everyone other days" do
    [[], ["K-6"]].each do |everyone|
      group = routine("Library Day", ["Year 3"], %w[TU FR])
      general = routine("Library Day", everyone, ["FR"])
      expected = contain_exactly([["Year 3"], %w[TU FR]], [everyone.empty? ? [] : ["Year 3", *everyone], ["FR"]])

      expect(saved_after([group], [general], [group])).to expected
      expect(saved_after([group], [general], [group, general], [general, group])).to expected
    end
  end

  it "changes the routine for the same years, not one that also covers others" do
    both = saved("Sport Uniform", ["Years 3-6"], ["FR"]) +
           saved("Sport Uniform", ["Years 3-4"], %w[TU FR]).map { |routine| routine.merge(fingerprint: "fp-group") }

    [both, both.reverse].each do |existing|
      expect(match([routine("Sport Uniform", ["Years 3-4"], %w[TH FR])], existing)).to eq([["fp-group", %w[TH FR]]])
    end
  end

  it "keeps every day when one newsletter lists them separately" do
    each_day = [routine("Library Day", ["Year 3"], ["TU"]), routine("Library Day", ["Year 3"], ["MO"])]

    expect(match(each_day, saved("Library Day", ["Year 3"], %w[MO TU]))).to eq([["fp-saved", %w[MO TU]]] * 2)
  end

  it "keeps everyone's new days when the same newsletter repeats some of them for one year" do
    both = [routine("Library Day", [], %w[TU FR]), routine("Library Day", ["Year 3"], ["TU"])]

    expect(match(both, saved("Library Day", ["Year 3"], ["MO"]), with: matcher))
      .to eq([["fp-saved", %w[TU FR]], ["fp-saved", []]])
  end

  it "gives everyone's new days to everyone's routine, not to one year's with the same name" do
    group = saved("Library Day", ["Year 3"], %w[MO TU]).map { |routine| routine.merge(fingerprint: "fp-group") }
    existing = group + saved("Library Day", [], %w[TU FR])

    expect(match([routine("Library Day", ["K-6"], ["TU"])], existing)).to eq([["fp-saved", ["TU"]]])
  end

  it "leaves out the reminders of two groups for days that everyone has" do
    both = [routine("Library Day", ["Year 3"], %w[MO TU]), routine("Library Day", ["Year 4"], ["MO"])]

    expect(match(both, saved("Library Day", [], %w[MO TU]))).to eq([["fp-saved", []]] * 2)
  end

  it "keeps the same routine in two terms as two" do
    terms = [["Library Day", "Term 3"], ["Library Days", "Term 4"]].map do |title, label|
      routine(title, ["Year 3"], ["MO"]).merge("effective_label" => label)
    end

    expect(match(terms, []).size).to eq(2)
  end

  it "takes new days that are for the same years, or for no year in particular" do
    band = saved("Band Practice", ["Year 5"], ["TU"])

    expect(match([routine("Band Practice", ["Year 5"], ["TH"])], band, with: matcher)).to eq([["fp-saved", ["TH"]]])
    expect(match([routine("Band Practice", [], ["TH"])], band, with: matcher)).to eq([["fp-saved", ["TH"]]])
  end

  it "applies the same rules to the routine that the AI picks" do
    library = saved("Library Day", [], %w[MO TU])
    groups = [routine("Library Day", ["K-2"], ["MO"]), routine("Library Day", ["Year 3"], ["TU"]),
              routine("Library Day", ["Year 4"], ["TH"])]

    expect(match(groups, library, with: matcher)).to eq([["fp-saved", []], ["fp-saved", []], [:own, ["TH"]]])
  end

  it "still recognises a routine whose years or days a parent has changed" do
    original = routine("Library Day", ["Year 3"], ["TU"])
    id = SchoolBell::Dedup::Deduper.routine_fingerprint(original)
    changes = { fingerprint: id, edited_fields: %w[year_groups days_of_week] }
    edited = saved("Library Day", ["Years 3-4"], ["TH"]).map { |routine| routine.merge(changes) }

    entry = run_matcher(fallback_matcher, routines: [original], existing_routines: edited)[:routines].first
    expect(entry).to include(fingerprint: id, action: :merge)
  end
end
