# frozen_string_literal: true

require "spec_helper"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../../lib/dedup/duplicate_matcher"

# The same event or routine, written differently or with different details.
RSpec.describe SchoolBell::Dedup::DuplicateMatcher, "when a newsletter repeats something" do
  include_context "duplicate matcher fixtures"

  def event(title = "Swimming Carnival", **fields)
    { "title" => title, "start_date" => "2026-11-10" }.merge(fields.transform_keys(&:to_s))
  end

  def routine(title, **fields)
    { "title" => title, "days_of_week" => ["TU"] }.merge(fields.transform_keys(&:to_s))
  end

  def saved(item, letter, status: "pending", **fields)
    item.merge("fingerprint" => letter * 64, "status" => status).merge(fields.transform_keys(&:to_s))
  end

  def match(*events, saved: [], routines: [], with: fallback_matcher)
    run_matcher(with, events: events, existing_notices: saved, existing_routines: routines)
  end

  def outcomes(...)
    match(...)[:events].map { |entry| [entry[:action], entry[:fingerprint][0]] }
  end

  it "joins two mentions for the same years, whatever each asks them to do" do
    actions = ["Return the form", "Bring a towel"]
    mentions = actions.map { |action| event(year_groups: ["Year 3"], action_required: action) }

    expect(match(*mentions)[:events].size).to eq(1)
  end

  it "keeps year groups with different things to bring apart, and fills a note from a second mention" do
    apart = [event(year_groups: ["Year 2"], prep_notes: "Biscuits"),
             event(year_groups: ["Year 3"], prep_notes: "Tea bags")]
    together = [event(year_groups: ["Year 3"]), event(year_groups: ["Year 3"], prep_notes: "Towel", prep_idea: "Hat")]

    expect(match(*apart)[:events].size).to eq(2)
    expect(match(*together)[:events].map { |entry| entry[:event].values_at("prep_notes", "prep_idea") })
      .to eq([%w[Towel Hat]])
  end

  it "adds no year groups to the junior carnival from a general mention, also when neither has a time" do
    carnivals = { "Junior Swimming Carnival" => ["Years 3-4"], "Senior Swimming Carnival" => ["Years 5-6"],
                  "Swimming Carnival" => ["Years 3-6"] }.map { |title, years| event(title, year_groups: years) }

    years = match(*carnivals)[:events].map { |entry| entry[:event]["year_groups"] }
    expect(years).to eq([["Years 3-4"], ["Years 5-6"]])
  end

  it "adds a year when only another event, or the same one on another day, is saved for it" do
    carnival = saved(event(year_groups: ["Year 3"], start_time: "09:00"), "a")
    for_year_four = { year_groups: ["Year 4"], start_time: "13:00" }

    [event("Choir Concert", **for_year_four), event(**for_year_four, start_date: "2026-11-17")].each do |other|
      twilight = event("Swimming Carnival Twilight", year_groups: ["Years 3-4"])
      expect(match(twilight, saved: [carnival, saved(other, "b")])[:events])
        .to contain_exactly(include(fingerprint: "a" * 64, event: include("year_groups" => ["Years 3-4"])))
    end
  end

  # The general event took its room from the Year 3 mention in an earlier issue.
  it "keeps another year group's room apart from a general event that has one" do
    general = saved(event(location: "Library"), "a")

    expect(outcomes(event(year_groups: ["Year 3"], location: "Library"), saved: [general])).to eq([[:merge, "a"]])
    expect(match(event(year_groups: ["Year 5"], location: "School Hall"), saved: [general])[:events])
      .to contain_exactly(include(action: :possible_duplicate, event: include("possible_duplicate_of" => "a" * 64)))
  end

  it "keeps another year group's room apart when the general notice in the same newsletter has a room" do
    rooms = [event(location: "Library", year_groups: []), event(location: "School Hall", year_groups: ["Year 5"])]

    [rooms, rooms.reverse].each { |events| expect(match(*events)[:events].map { |entry| entry[:event] }).to eq(events) }
    expect(outcomes(*rooms, saved: [saved(rooms.first, "a")]).map(&:first)).to eq(%i[merge possible_duplicate])
  end

  it "keeps both rooms when the general notice has one too, even if the event is saved or listed without a room" do
    rooms = [event(location: "Library"), event(location: "School Hall", year_groups: ["Year 5"])]

    rooms.permutation do |events|
      expect(outcomes(*events, saved: [saved(event, "a")]).map(&:first)).to eq(%i[merge possible_duplicate])
    end
    [*rooms, event].permutation do |events|
      expect(match(*events)[:events].map { |entry| entry[:event].values_at("location", "year_groups") })
        .to contain_exactly(["Library", satisfy { |years| years.to_a.empty? }], ["School Hall", ["Year 5"]])
    end
  end

  it "keeps both rooms when each newsletter also repeats the general notice" do
    first = match(event, event(year_groups: ["Year 3"], location: "Library"))[:events].first
    general = saved(event(**first[:event].slice("year_groups", "location").transform_keys(&:to_sym)), "a")

    second = match(event, event(year_groups: ["Year 5"], location: "School Hall"), saved: [general])[:events]
    expect(second).to contain_exactly(
      include(action: :merge, fingerprint: "a" * 64, event: hash_excluding("location")),
      include(action: :possible_duplicate, event: include("location" => "School Hall", "year_groups" => ["Year 5"]))
    )
  end

  it "gives a saved event for every child the news from the general mention, whatever one year group adds" do
    [[], ["K-6"]].each do |everyone|
      saved_events = [saved(event(year_groups: everyone, location: "School Hall"), "a")]
      news = { year_groups: everyone, start_time: "18:00", source_quote: "The carnival starts at 18:00" }

      [event(**news, location: "Library"), event(year_groups: ["Year 3"])].permutation do |mentions|
        expect(match(*mentions, saved: saved_events)[:events])
          .to contain_exactly(include(action: :merge, event: include("location" => "Library", "start_time" => "18:00")))
      end
      [event(**news), event(year_groups: ["Year 3"], location: "Library")].permutation do |mentions|
        expect(match(*mentions, saved: saved_events)[:events]).to contain_exactly(
          include(action: :merge, event: event(**news, mentions: [{ quote: news[:source_quote] }])),
          include(action: :possible_duplicate, event: include("location" => "Library", "year_groups" => ["Year 3"]))
        )
      end
    end
  end

  [[], ["K-6"]].each do |everyone|
    describe "when an event for #{everyone.first || "every child"} is saved and an issue lists two sessions" do
      let(:cards) { [saved(event(year_groups: everyone, location: "School Hall"), "a")] }

      it "keeps one year group's room off the saved event" do
        sessions = %w[08:00 15:30].map { |time| event(year_groups: everyone, start_time: time) }
        library = event(year_groups: ["Year 3"], location: "Library")

        expect(match(*sessions, library, saved: cards)[:events]).to include(
          include(action: :merge, event: hash_excluding("location")),
          include(action: :possible_duplicate, event: include("location" => "Library", "year_groups" => ["Year 3"]))
        )
      end

      it "gives the saved event the news for everyone, not only the year group it is listed with" do
        sessions = [["Year 3", "Library", "08:00"], ["Year 4", "Room 5", "15:30"]].map do |year, room, time|
          event(year_groups: [year], location: room, start_time: time)
        end
        news = event(year_groups: everyone, action_required: "Book online")

        expect(match(*sessions, news, saved: cards)[:events])
          .to include(include(action: :merge, event: include("action_required" => "Book online")))
      end
    end
  end

  it "gives the next issue's repeat of both lines to both saved cards, also after a parent skips one year group's" do
    library = event(year_groups: ["Year 3"], location: "Library")
    id = SchoolBell::Dedup::Deduper.fingerprint(library)

    %w[pending skipped].product([[], ["K-6"]]).each do |status, everyone|
      cards = [saved(event(year_groups: everyone, location: "Top Oval"), "a"),
               library.merge("fingerprint" => id, "status" => status)]
      [event(year_groups: everyone), library].permutation do |mentions|
        expect(match(*mentions, saved: cards)[:events].map { |entry| [entry[:fingerprint], entry[:event]["location"]] })
          .to contain_exactly(["a" * 64, nil], [id, "Library"])
      end
    end
  end

  it "makes no second card when a parent has corrected the room and the newsletter repeats itself" do
    mentions = [event, event(year_groups: ["Year 3"], location: "Library")]
    card = match(*mentions)[:events].first
    corrected = card[:event].merge("fingerprint" => card[:fingerprint], "location" => "Top Oval", "status" => "pending")

    expect(match(*mentions, saved: [corrected])[:events])
      .to contain_exactly(include(action: :merge, fingerprint: card[:fingerprint]))
  end

  it "adds the years that a newsletter names to a saved event, even beside a general mention" do
    carnival = saved(event(year_groups: ["Year 3"]), "a")
    [event, event(year_groups: ["Year 5"])].permutation.each do |mentions|
      expect(match(*mentions, saved: [carnival])[:events])
        .to contain_exactly(include(action: :merge, event: include("year_groups" => ["Year 5"])))
    end
  end

  it "keeps another year group's room apart, however sure the AI is" do
    allow(decisions_client).to receive(:decide) do |questions:, **|
      questions.to_h { |key, _| [key, key.end_with?("_dup") ? { "choice" => "n0", "confidence" => 0.95 } : 0.9] }
    end
    library = saved(event("Year 3 Information Evening", year_groups: ["Year 3"], location: "Library"), "a")
    hall = event("Year 4 Information Evening", year_groups: ["Year 4"], location: "School Hall")

    expect(match(hall, saved: [library], with: matcher)[:events].first).to include(action: :possible_duplicate)
  end

  { "School Photos" => ["Room 12", :possible_duplicate], "School Photo Day" => ["Library", :merge] }
    .each do |picked, (room, action)|
      it "gives Year 5's #{room} only to Year 5, when the AI picks #{picked}" do
        allow(decisions_client).to receive(:decide) do |input:, questions:, **|
          id = input[:candidates].find { |candidate| candidate[:title] == picked }[:id]
          questions.to_h { |key, _| [key, key.end_with?("_dup") ? { "choice" => id, "confidence" => 0.95 } : 0.9] }
        end
        cards = [saved(event("School Photos", year_groups: ["K-6"], location: "School Hall"), "a"),
                 saved(event("School Photo Day", year_groups: ["Year 5"], location: "Room 12"), "b")]
        photos = event("School Photos", year_groups: ["Year 5"], location: room)

        expect(match(photos, saved: cards, with: matcher)[:events])
          .to contain_exactly(include(action: action, event: include("year_groups" => ["Year 5"])))
      end
    end

  it "keeps the news that an event is off when the same newsletter also lists it" do
    %w[Cancelled Postponed].each do |news|
      both = [event, event("Swimming Carnival #{news}")]
      flagged = include(action: :possible_duplicate, event: include("title" => both.last["title"]))

      [both, both.reverse].each do |events|
        expect(match(*events, saved: [saved(event, "a")])[:events]).to include(flagged)
      end
      expect(match(*both)[:events].size).to eq(2)
    end
  end

  it "doesn't tell the other children that an event is off when only one year group's is" do
    off = event("Swimming Carnival Cancelled", year_groups: ["Year 3"])
    [[], ["K-6"], ["Years 3-6"]].each do |years|
      [off, event(year_groups: years)].permutation do |events|
        expect(match(*events)[:events].map { |entry| entry[:event].values_at("title", "year_groups") })
          .to contain_exactly(["Swimming Carnival Cancelled", ["Year 3"]], ["Swimming Carnival", years])
      end
    end
    for_everyone = [event("Swimming Carnival Cancelled"), event(year_groups: ["Year 3"])]
    expect(match(*for_everyone)[:events].map { |entry| entry[:event]["title"] }).to eq(["Swimming Carnival Cancelled"])
  end

  it "never flags an event as a duplicate of itself after a parent renamed or moved it" do
    allow(decisions_client).to receive(:decide) do |questions:, **|
      questions.to_h { |key, _| [key, key.end_with?("_dup") ? { "choice" => "n0", "confidence" => 0.6 } : 0.9] }
    end
    whole_school = event("Mufti Day", year_groups: ["Whole School"])
    id = SchoolBell::Dedup::Deduper.fingerprint(whole_school)

    [{ "title" => "Wear anything day" }, { "start_date" => "2026-11-11" }].each do |change|
      edited = whole_school.merge(change, "fingerprint" => id, "status" => "pending")
      expect(match(event("Mufti Day"), saved: [edited], with: matcher)[:events].first)
        .to include(action: :merge, fingerprint: id)
    end
  end

  it "still updates something for every child when the years are listed another way" do
    allow(decisions_client).to receive(:decide) do |questions:, **|
      questions.to_h { |key, _| [key, key.end_with?("_dup") ? { "choice" => "x0", "confidence" => 0.95 } : 0.9] }
    end
    everyone = [[], ["K-6"], ["Years K-6"], ["K-2", "Years 3-6"], SchoolBell::YearGroups::PRIMARY_YEAR_GROUPS]

    everyone.permutation(2) do |before, now|
      fair, library = [event("Book Fair", location: "Library"), routine("Library Day")]
                      .map { |item| saved(item.merge("year_groups" => before), "a") }
      expect(outcomes(event("Book Fair", location: "School Hall", year_groups: now), saved: [fair]))
        .to eq([[:merge, "a"]]), "#{before} then #{now}"
      moved = routine("Library Day", days_of_week: ["WE"], year_groups: now)
      expect(run_matcher(matcher, routines: [moved], existing_routines: [library])[:routines])
        .to contain_exactly(include(action: :merge, fingerprint: "a" * 64)), "#{before} then #{now}"
    end
  end

  describe "spelled another way" do
    [
      ["School Fête", "School Fete"], ["Grandparent's Day", "Grandparents Day"],
      ["Father’s Day Stall", "Fathers' Day Stall"], ["Mother´s Day", "Mother's Day"], ["Mother`s Day", "Mother's Day"],
      ["\u2764\uFE0F Disco", "Disco"]
    ].each do |first, second|
      it "sees #{first.inspect} and #{second.inspect} as one event" do
        expect(match(event(first), event(second))[:events].size).to eq(1)
        expect(outcomes(event(second), saved: [saved(event(first), "a")])).to eq([[:merge, "a"]])
      end
    end

    it "sees one routine named two ways in one newsletter" do
      day = routine("Library Day", year_groups: ["Year 3"])
      two_names = [day, routine("Library Days", year_groups: ["Yr 3"], effective_label: "Term 4")]

      expect(run_matcher(fallback_matcher, routines: two_names)[:routines].map { |entry| entry[:routine] })
        .to eq([day.merge("effective_label" => "Term 4")])
      others = [day.merge("days_of_week" => ["WE"]), day.merge("year_groups" => ["Year 4"]), routine("Sport")]
      expect(run_matcher(fallback_matcher, routines: [day, *others])[:routines].size).to eq(4)
    end

    it "keeps two routines when one name says more than the other, even if one of them was skipped" do
      band, senior = ["Band Practice", "Senior Band Practice"].map { |title| routine(title) }
      skipped = senior.merge("fingerprint" => described_class.routine_fingerprint(senior), "status" => "skipped")

      [[], [skipped]].each do |existing|
        entries = run_matcher(fallback_matcher, routines: [band, senior], existing_routines: existing)[:routines]
        expect(entries.map { |entry| entry[:fingerprint] })
          .to match_array([band, senior].map { |item| described_class.routine_fingerprint(item) })
      end
    end

    it "tells a saved routine about its new dates when the newsletter also uses another name" do
      day, days = ["Library Day", "Library Days"].map { |title| routine(title, year_groups: ["Year 3"]) }
      term2 = { "start_date" => "2027-04-20", "end_date" => "2027-07-02" }
      in_calendar, other = [days, day].map do |item|
        item.merge("fingerprint" => described_class.routine_fingerprint(item), "status" => "synced")
      end
      allow(decisions_client).to receive(:decide) do |questions:, **|
        questions.to_h { |key, _| [key, key.end_with?("_dup") ? { "choice" => "new_item", "confidence" => 0.9 } : 0.9] }
      end

      [[], [other.merge("status" => "skipped")]].each do |more|
        entries = run_matcher(matcher, routines: [day, days].map { |item| item.merge(term2) },
                                       existing_routines: [*more, in_calendar])[:routines]
        expect(entries.map { |entry| [entry[:action], entry[:fingerprint]] })
          .to eq([[:merge, in_calendar["fingerprint"]]])
      end
      both = run_matcher(matcher, routines: [day, days], existing_routines: [other, in_calendar])[:routines]
      expect(both.map { |entry| entry[:fingerprint] })
        .to contain_exactly(other["fingerprint"], in_calendar["fingerprint"])
    end

    it "leaves a skipped routine skipped when a rescan lists its two names the other way round" do
      day, days = ["Library Day", "Library Days"].map { |title| routine(title, year_groups: ["Year 3"]) }
      skipped = day.merge("fingerprint" => described_class.routine_fingerprint(day), "status" => "skipped")

      entries = run_matcher(fallback_matcher, routines: [days, day], existing_routines: [skipped])[:routines]
      expect(entries.map { |entry| [entry[:action], entry[:fingerprint]] }).to eq([[:merge, skipped["fingerprint"]]])
    end

    it "matches a repeated routine for a group that isn't a year, without asking the AI" do
      choir = saved(routine("Library & Reading", year_groups: ["Choir"]), "c")
      result = run_matcher(matcher, routines: [routine("Library and Reading", year_groups: ["Choir"])],
                                    existing_routines: [choir])

      expect(result[:routines].map { |entry| entry[:fingerprint] }).to eq(["c" * 64])
    end

    it "updates the copy of a routine that is in the calendar" do
      copies = [saved(routine("Library & Reading"), "a"), saved(routine("Library and Reading"), "b", status: "synced")]
      result = run_matcher(fallback_matcher, routines: [routine("Library, Reading")], existing_routines: copies)

      expect(result[:routines].map { |entry| entry[:fingerprint] }).to eq(["b" * 64])
    end

    it "updates the one in the calendar even when another copy has the same ID or an equally close name" do
      day = routine("Library Day")
      scanned = day.merge("fingerprint" => described_class.routine_fingerprint(day), "status" => "pending")
      typed = saved(day, "b", status: "synced")

      [day, routine("School Library")].each do |repeat|
        result = run_matcher(fallback_matcher, routines: [repeat], existing_routines: [scanned, typed])
        expect(result[:routines].map { |entry| entry[:fingerprint] }).to eq(["b" * 64])
      end
    end
  end

  describe "after a parent merged two events" do
    let(:kept) { saved(event("Sports Carnival", start_time: "09:00"), "a") }
    let(:merged_away) { saved(event("Athletics Day"), "b", status: "merged", merged_into: "a" * 64) }

    it "counts the merged one's name towards the event that was kept, whatever details are new" do
      [{}, { location: "Oval" }, { year_groups: ["Year 3"] }, { start_time: "09:00" }].each do |details|
        expect(outcomes(event("Athletics Day", **details), saved: [kept, merged_away])).to eq([[:merge, "a"]])
      end
    end

    it "asks again when it now has another time, or the kept event was skipped" do
      another_time = event("Athletics Day", start_time: "13:00")
      expect(outcomes(another_time, saved: [kept, merged_away]).map(&:first)).to eq([:new])
      skipped = kept.merge("status" => "skipped")
      with_place = event("Athletics Day", location: "Oval")
      expect(outcomes(with_place, saved: [skipped, merged_away]).map(&:first)).to eq([:new])
    end

    it "still knows the merged one at its own time" do
      at_its_own_time = merged_away.merge("start_time" => "13:00")
      repeat = event("Athletics Day", start_time: "13:00", location: "Oval")
      expect(outcomes(repeat, saved: [kept, at_its_own_time])).to eq([[:merge, "a"]])
    end

    context "when one of them had its own room" do
      let(:library) { { year_groups: ["Year 3"], location: "Library" } }
      let(:hall) { { year_groups: ["Year 5"], location: "School Hall" } }
      let(:in_the_library) { saved(event(**library), "b", status: "merged", merged_into: "a" * 64) }

      it "still knows the merged one in its own room, whichever is listed first" do
        kept_in_the_hall = [saved(event(location: "School Hall"), "a"),
                            saved(event(location: "School Hall", year_groups: ["Year 5", "Year 3"]), "a")]
        kept_in_the_hall.each do |kept|
          both = [event(**hall, start_time: "18:00"), event(**library, start_time: "18:00")]
          [[both.last], both, both.reverse].each do |events|
            entries = match(*events, saved: [kept, in_the_library])[:events]
            expect(entries.map { |entry| entry.values_at(:action, :fingerprint) }.uniq).to eq([[:merge, "a" * 64]])
            from_library = entries.find { |entry| entry[:event]["location"] == "Library" }
            expect(from_library).to include(merged_id: "b" * 64)
          end
        end
      end

      it "asks again about other years there, or when the two rooms now have other times" do
        in_the_hall = saved(event(location: "School Hall"), "a")
        year6 = event(year_groups: ["Year 6"], location: "Library", start_time: "18:00")
        expect(outcomes(year6, saved: [in_the_hall, in_the_library]).map(&:first)).to eq([:possible_duplicate])

        two_times = [event(location: "School Hall", start_time: "19:00"), event(**library, start_time: "18:00")]
        expect(outcomes(*two_times, saved: [in_the_hall, in_the_library]).map(&:first))
          .to eq(%i[merge possible_duplicate])
      end

      it "keeps a second room apart when the newsletter only uses the merged one's name" do
        rooms = [library, hall].map { |room| event("Athletics Day", **room, start_time: "09:00") }
        at_its_own_time = merged_away.merge("start_time" => "13:00")
        later = rooms.map { |room| room.merge("start_time" => "13:00") }

        [[rooms, merged_away], [rooms, merged_away.merge("start_time" => "09:00")], [later, at_its_own_time]]
          .each do |events, merged|
            expect(outcomes(*events, saved: [kept, merged]).map(&:first)).to eq(%i[merge new])
          end
      end
    end

    it "keeps a second session apart when it uses the merged one's name" do
      sessions = [event("Sports Carnival", start_time: "09:00"), event("Athletics Day", start_time: "13:00")]
      without_time = saved(event("Sports Carnival"), "a")
      expect(outcomes(*sessions, saved: [without_time, merged_away]).map(&:first)).to eq(%i[merge new])
    end

    it "says which merged event it repeats, so that the parent's choice between the two is kept" do
      ["b" * 64, SchoolBell::Dedup::Deduper.fingerprint(event("Athletics Day"))].each do |id|
        saved_events = [kept, merged_away.merge("fingerprint" => id)]
        entry = match(event("Athletics Day"), saved: saved_events)[:events].first
        expect(entry).to include(fingerprint: "a" * 64, merged_id: id)
      end
      expect(match(event("Sports Carnival"), saved: [kept, merged_away])[:events].first).not_to have_key(:merged_id)
    end
  end

  describe "held in several sessions" do
    let(:sessions) do
      [saved(event(start_time: "09:00", year_groups: ["Year 3"]), "a"),
       saved(event(start_time: "12:00", year_groups: ["Year 5"]), "b")]
    end

    it "adds a general mention to one session without its year groups" do
      general = event(year_groups: ["Year 3", "Year 5"])
      result = match(general, saved: sessions)[:events]
      expect(result.map { |entry| [entry[:fingerprint], entry[:event]["year_groups"]] }).to eq([["a" * 64, []]])

      new_sessions = sessions.map { |item| item.except("fingerprint", "status") }
      [[*new_sessions, general], [general, *new_sessions]].each do |items|
        expect(match(*items)[:events].map { |entry| entry[:event]["year_groups"] }).to eq([["Year 3"], ["Year 5"]])
      end
    end

    it "recognises a session saved under a general mention's years, so a skipped one stays skipped" do
      new_sessions = sessions.map { |item| item.except("fingerprint", "status") }
      [["Whole School"], ["Year 3", "Year 5"]].each do |years|
        id = SchoolBell::Dedup::Deduper.fingerprint(new_sessions.first.merge("year_groups" => ["Year 3"] | years))
        skipped = new_sessions.first.merge("status" => "skipped", "fingerprint" => id)
        result = match(*new_sessions, event(year_groups: years), saved: [skipped])[:events]
        expect(result.map { |entry| [entry[:action], entry[:event]["start_time"]] })
          .to contain_exactly([:merge, "09:00"], [:new, "12:00"])
      end
    end

    it "doesn't give a general mention's years to one session when the saved event is somewhere else" do
      library = sessions.map { |item| item.except("fingerprint", "status").merge("location" => "Library") }
      general = event(year_groups: ["Year 3", "Year 5"])
      result = match(*library, general, saved: [saved(event(location: "School Hall"), "a")])[:events]
      expect(result.map { |entry| entry[:event]["year_groups"] }).to eq([["Year 3"], ["Year 5"]])
    end

    it "still adds a year that no session names, so that those families don't miss the event" do
      general = event(year_groups: ["Years 3-5"])
      [[general], [event, general]].each do |mentions|
        result = match(*mentions, saved: sessions)[:events]
        expect(result.map { |entry| entry[:event]["year_groups"] }).to eq([["Year 4"]])
      end

      new_sessions = sessions.map { |item| item.except("fingerprint", "status") }
      years = match(*new_sessions, general)[:events].map { |entry| entry[:event]["year_groups"] }
      expect(years).to eq([["Year 3", "Year 4"], ["Year 5"]])
    end

    it "gives a year group's note to its own session, even beside a general mention" do
      rooms = sessions.zip(["School Hall", "Library"]).map do |item, room|
        item.merge("start_time" => "09:00", "location" => room)
      end
      note = event(year_groups: ["Year 5"], action_required: "Bring a cap")
      [sessions, rooms].product([[event, note], [note, event]]).each do |earlier, mentions|
        result = match(*mentions, saved: earlier)[:events]
        expect(result.map { |entry| [entry[:fingerprint], entry[:event]["year_groups"]] })
          .to eq([["b" * 64, ["Year 5"]]])
      end

      # The years of the other room are never added, whatever else the newsletter says.
      with_its_room = [event(year_groups: ["Year 3", "Year 5"]), note.merge("location" => "Library"), event]
      other_name = [event, note].map { |item| item.merge("title" => "Swimming Carnival Day") }
      [with_its_room, other_name].each do |mentions|
        years_of_others = match(*mentions, saved: rooms)[:events].map do |entry|
          entry[:event]["year_groups"].to_a - (entry[:fingerprint] == "b" * 64 ? ["Year 5"] : [])
        end
        expect(years_of_others).to all(be_empty)
      end
    end

    it "gives each year group's news to its own card when a newsletter names both beside a general mention" do
      rooms = sessions.zip(["School Hall", "Library"]).map do |item, room|
        item.except("start_time").merge("location" => room)
      end
      note = event(year_groups: ["Year 5"], action_required: "Bring a cap")
      [sessions, rooms].each do |cards|
        [cards.first.except("fingerprint", "status"), event(year_groups: ["Year 3"])].each do |year3|
          [event, year3, note].permutation do |mentions|
            result = match(*mentions, saved: cards)[:events].group_by { |entry| entry[:fingerprint][0] }
            news = result.transform_values { |entries| entries.map { |entry| entry[:event] } }
            expect(news.fetch("b").filter_map { |item| item["action_required"] }).to eq(["Bring a cap"])
            expect(news.fetch("a").flat_map { |item| item.values_at("action_required", "year_groups") }.flatten.compact)
              .to all(eq("Year 3"))
          end
        end
      end
    end

    it "adds no year groups when the general mention comes first, whoever the other session is for" do
      [[["Kindergarten"], []], [["Year 3", "Year 4"], ["Year 4", "Year 5"]]].each do |years|
        sessions = %w[17:00 18:30].zip(years).map { |time, group| event(start_time: time, year_groups: group) }
        cards = match(event, *sessions)[:events].map { |entry| entry[:event] }
        expect(cards.map { |card| card.values_at("start_time", "year_groups") }).to eq(%w[17:00 18:30].zip(years))
      end
    end

    it "shows a whole-school event with sessions for some years to the other years too" do
      other_years = ["Kindergarten", "Year 1", "Year 2", "Year 4", "Year 6"]
      new_sessions = sessions.map { |item| item.except("fingerprint", "status") }

      ["K-6", "Whole School"].each do |label|
        general = event(year_groups: [label])
        expect(match(general, saved: sessions)[:events].first[:event]["year_groups"]).to eq(other_years)
        [[*new_sessions, general], [general, *new_sessions]].each do |items|
          years = match(*items)[:events].map { |entry| entry[:event]["year_groups"] }
          expect(years).to eq([["Year 3", *other_years], ["Year 5"]])
        end
      end
    end

    it "adds no year groups when the sessions have names of their own" do
      junior, senior = sessions.zip(["Junior Swimming Carnival", "Senior Swimming Carnival"]).map do |item, title|
        item.merge("title" => title)
      end
      result = match(event(year_groups: ["Year 3", "Year 5"]), saved: [junior, senior])[:events]
      expect(result.map { |entry| entry[:event]["year_groups"] }).to eq([[]])
    end

    it "stays for every child when the general mention comes after two years' own notes" do
      notes = [["Year 3", "Bring goggles"], ["Year 5", "Bring a cap"]].map do |year, note|
        event(year_groups: [year], action_required: note)
      end
      [[], ["K-6"]].each do |everyone|
        cards = match(*notes, event(start_time: "09:00", year_groups: everyone))[:events].map { |entry| entry[:event] }
        expect(cards.map { |card| card["action_required"] }).to eq(["Bring goggles", "Bring a cap"])
        expect(SchoolBell::Dedup::Deduper.for_every_child?(cards.first)).to be(true)
      end

      in_an_earlier_issue = notes.zip(%w[a b]).map { |note, letter| saved(note, letter) }
      result = match(event(year_groups: ["K-6"]), saved: in_an_earlier_issue)[:events]
      expect(result.map { |entry| entry[:event]["year_groups"] }).to eq([["K-6"]])
    end

    it "keeps every year on a card of its own, because the news is for those families too" do
      allow(decisions_client).to receive(:decide) do |questions:, **|
        questions.to_h { |key, _| [key, key.end_with?("_dup") ? { "choice" => "n0", "confidence" => 0.95 } : 0.5] }
      end
      years = ["Year 3", "Year 4", "Year 5"]
      in_the_pool = sessions.map { |item| item.merge("location" => "School Pool") }
      news = [event("Swimming Carnival Cancelled"), event(start_date: "2026-11-17"),
              event("Swim Day", location: "Lake"), event("Swim Day")]

      results = news.map do |item|
        entry = match(item.merge("year_groups" => years), saved: in_the_pool, with: matcher)[:events].first
        [entry[:action], entry[:event]["year_groups"]]
      end
      expect(results).to eq(([[:possible_duplicate, years]] * 3) << [:merge, ["Year 4"]])

      swim_day = [event("Swim Day"), event("Swim Day", year_groups: years)]
      expect(match(*swim_day, saved: in_the_pool, with: matcher)[:events])
        .to contain_exactly(include(action: :merge, event: include("year_groups" => ["Year 4"])))
    end

    it "keeps two rooms apart in one newsletter that also has a general mention" do
      rooms = [["Hall", "Year 5"], ["Library", "Year 3"]].map do |room, year|
        event(start_time: "18:00", location: room, year_groups: [year])
      end
      result = match(event(start_time: "18:00"), *rooms)[:events].map { |entry| entry[:event] }
      expect(result.map { |item| item.values_at("location", "year_groups") })
        .to eq([["Hall", ["Year 5"]], ["Library", ["Year 3"]]])
    end

    it "keeps one year group's room for that year when the event for every child has another room" do
      oval = event(year_groups: ["Year 5"], location: "Top Oval")
      hall = event(year_groups: [], location: "School Hall")

      [[], ["K-6"]].each do |everyone|
        general = event(year_groups: everyone)
        cards = match(oval, hall, general)[:events].map { |entry| entry[:event] }
        expect(cards.map { |card| card.values_at("location", "year_groups") })
          .to eq([["Top Oval", ["Year 5"]], ["School Hall", []]])

        result = match(general, saved: [saved(oval, "a"), saved(hall, "b")])[:events]
        expect(result.map { |entry| [entry[:fingerprint], entry[:event]["year_groups"]] }).to eq([["a" * 64, []]])
      end
    end

    it "keeps each year's own note and due date, but one card when they have none" do
      own_details = { action_required: ["Bring goggles", "Bring a cap"], deadline: %w[2026-11-03 2026-11-06] }
      own_details.each do |field, details|
        year3, year5 = ["Year 3", "Year 5"].zip(details).map { |year, own| event(year_groups: [year], field => own) }
        [event(start_time: "09:00"), event(year_groups: ["K-6"])].product([0, 1]).each do |general, place|
          cards = match(*[year3, year5].insert(place, general))[:events].map { |entry| entry[:event] }
          expect(cards.map { |card| card[field.to_s] }).to eq(details)
          expect(cards.last["year_groups"]).to eq(["Year 5"])
        end
      end

      no_details = [["Year 3"], ["Year 5"]].map { |years| event(year_groups: years) }
      expect(match(event, *no_details)[:events].map { |entry| entry[:event]["year_groups"] }).to eq([[]])
    end

    it "keeps two rooms apart when each is for other children, but not a room written two ways" do
      hall, library = [["School Hall", "Year 5"], ["Library", "Year 3"]].map do |room, year|
        event(start_time: "18:00", location: room, year_groups: [year])
      end
      [[], ["Whole School"]].each do |everyone|
        general = saved(event(start_time: "18:00", year_groups: everyone), "a")
        expect(outcomes(library, hall, saved: [general]).map(&:first)).to eq(%i[merge possible_duplicate])
      end

      in_the_hall = saved(event(start_time: "18:00", location: "the Hall"), "a")
      expect(outcomes(hall, saved: [in_the_hall])).to eq([[:merge, "a"]])
    end

    it "tells the AI the start times" do
      asked = nil
      allow(decisions_client).to receive(:decide) do |input:, **|
        asked = input
        raise SchoolBell::Extraction::DecisionError, "offline"
      end
      match(event(start_time: "17:00"), saved: [sessions.first], with: matcher)

      expect(asked[:new_events].first[:start_time]).to eq("17:00")
      expect(asked[:candidates].first[:start_time]).to eq("09:00")
    end
  end

  describe "with other details in the same newsletter" do
    def combined(first, second) = match(first, second)[:events].map { |entry| entry[:event] }

    it "fills in what one mention leaves out, and keeps the longer quote" do
      table = event("End of Year Mass – Whole School", year_groups: ["Year 3"], all_day: true,
                                                       source_quote: "End of Year Mass - 10 Dec")
      quote = "Join us for the End of Year Mass on Thursday 10 November at 9:30am in the School Hall."
      body = event("End of Year Mass: Whole School", year_groups: ["Whole School"], start_time: "09:30",
                                                     end_time: "10:30", location: "School Hall", source_quote: quote)

      expect(combined(table, body)).to contain_exactly(
        include("start_time" => "09:30", "end_time" => "10:30", "all_day" => false, "location" => "School Hall",
                "year_groups" => contain_exactly("Year 3", "Whole School"), "source_quote" => quote,
                "mentions" => have_attributes(size: 2))
      )
    end

    it "keeps the longer quote and the last day when a later mention has less" do
      full = event("School Camp", end_date: "2026-11-12", source_quote: "Longer camp quote here", year_groups: [])

      expect(combined(full, event("School Camp", source_quote: "Short")))
        .to contain_exactly(include("end_date" => "2026-11-12", "source_quote" => "Longer camp quote here"))
    end

    it "keeps two sessions that differ only in time, or only in year group" do
      junior = event(start_time: "09:00", year_groups: ["Year 3"])
      seniors = { "time" => event(start_time: "11:00", year_groups: ["Year 3"]),
                  "years" => event("Swimming Carnivals", start_time: "09:00", year_groups: ["Year 5"]) }

      expect(seniors.transform_values { |senior| combined(junior, senior).size }).to eq("time" => 2, "years" => 2)
    end

    it "joins two names that share a long quote, and keeps at most 5 mentions" do
      headings = ["Band Concert", "Evening Recital"].map { |title| event(title, source_quote: band_concert_quote) }
      seven = (1..7).map { |number| event("School Camp", source_quote: "Quote #{number}") }

      expect(combined(*headings).map { |item| item["title"] }).to eq(["Band Concert"])
      expect(match(*seven)[:events].map { |entry| entry[:event]["mentions"].size }).to eq([5])
    end

    it "takes the real last day over a single date, and ignores one before the event starts" do
      outcomes = { "later" => "2026-11-12", "earlier" => "2026-11-09" }.transform_values do |last_day|
        list, article = [nil, last_day].map { |day| event("Year 6 Camp", end_date: day) }
        orders = last_day == "2026-11-12" ? [[list, article], [article, list]] : [[list, article]]
        orders.map { |first, second| combined(first, second).map { |camp| camp["end_date"] } }
      end
      expect(outcomes).to eq("later" => [["2026-11-12"]] * 2, "earlier" => [[nil]])
    end

    it "never ends before it starts" do
      juniors, seniors = [{ end_time: "18:00" }, { start_time: "18:30" }].map { |times| event("School Disco", **times) }
      times = combined(juniors, seniors).map { |disco| disco.values_at("start_time", "end_time") }
      expect(times).to eq([["18:30", nil]])
    end

    it "still asks for a review when an unsure mention gave some of the details" do
      sure = event("Excursion", needs_review: false)
      unsure = event("Excursion", start_time: "07:15", needs_review: true)
      expect(combined(sure, unsure).map { |item| item["needs_review"] }).to eq([true])
      expect(combined(sure, unsure.except("start_time")).map { |item| item["needs_review"] }).to eq([false])
    end
  end

  it "recognises an event that was saved as Whole School by the AI, so a skipped one stays skipped" do
    id = SchoolBell::Dedup::Deduper.fingerprint(event("Trivia Night", year_groups: ["Whole School"]))
    skipped = event("Trivia Night", year_groups: ["Whole School"], status: "skipped", fingerprint: id)

    expect(match(event("Trivia Night"), saved: [skipped])[:events].first).to include(action: :merge, fingerprint: id)
  end

  it "recognises an event saved under every label its mentions gave, so a skipped one stays skipped" do
    [[["Year 3"], []], [["K-6"], []], [["Year 3"], ["Yr 3"]], [["K-6"], ["Year 3"]]].each do |first, second|
      id = SchoolBell::Dedup::Deduper.fingerprint(event("Trivia Night", year_groups: first | second))
      skipped = event("Trivia Night", year_groups: first | second, status: "skipped", fingerprint: id)
      mentions = [first, second].map { |years| event("Trivia Night", year_groups: years) }

      expect(match(*mentions, saved: [skipped])[:events]).to contain_exactly(include(action: :merge, fingerprint: id))
    end
  end

  describe "beside a weekly routine" do
    let(:band) { saved(routine("Band Practice", year_groups: ["K-6"]), "r") }

    it "keeps news about the routine, with or without the AI, though the AI takes it for the routine" do
      allow(decisions_client).to receive(:decide) do |questions:, **|
        questions.to_h { |key, _| [key, key.end_with?("_dup") ? { "choice" => "x0", "confidence" => 0.9 } : 0.9] }
      end
      titles = ["Band Practice Cancelled", "No Band Practice", "Final Band Practice", "Band Practice Moved to the Hall",
                "Band Practice Suspended", "Band Practice Relocated", "Band Practice Closed",
                "Band Practice on Pause", "Band Practice Won't Run"]

      [fallback_matcher, matcher].each do |engine|
        left_out = titles.reject { |title| match(event(title), routines: [band], with: engine)[:dropped].empty? }
        expect(left_out).to eq([])
      end
      expect(match(event("Bring your instrument"), routines: [band], with: matcher)[:dropped].size).to eq(1)
    end

    it "keeps a concert, or a themed week, that is named like the routine" do
      library = saved(routine("Library Day"), "r")

      expect(match(event("Band Practice Concert"), routines: [band])[:dropped]).to be_empty
      expect(match(event("Library Week"), routines: [library])[:dropped]).to be_empty
    end

    it "keeps an event for more children than the routine covers, because nobody else would hear of it" do
      juniors = saved(routine("Sports Uniform", year_groups: ["Years 3-4"]), "r")
      dropped = [["K-6"], ["Years 3-6"], ["Year 3"]].map do |years|
        match(event("Sports Uniform", year_groups: years), routines: [juniors])[:dropped]
          .map { |entry| entry.values_at(:reason, :matched_fingerprint) }
      end
      expect(dropped).to eq([[], [], [["routine_overlap", "r" * 64]]])
    end

    it "leaves out a plain reminder, also for one of the years it covers" do
      ["Band Practice", "Band Practice Reminder", "Band Practice This Tuesday"].each do |title|
        expect(match(event(title, year_groups: ["Year 3"]), routines: [band])[:dropped].size).to eq(1), title
      end
    end
  end
end
