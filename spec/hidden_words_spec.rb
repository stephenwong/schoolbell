# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/hidden_words"

RSpec.describe SchoolBell::HiddenWords do
  def event(title, **) = { title: title }.merge(**)

  def hidden_by(record, hidden:, keep: [])
    described_class.split([record], hidden_words: hidden, keep_words: keep).last.map(&:last).first
  end

  it "matches whole words in the title or section, whatever the plural, case or ampersand" do
    cases = {
      "Mass finds Masses" => [event("Two Masses"), ["Mass"]],
      "Masses finds Mass" => [event("End of Year Mass"), ["masses"]],
      "meeting finds meetings" => [event("P&C Meetings"), ["meeting"]],
      "service finds services" => [event("Prayer Services"), ["service"]],
      "bus finds buses" => [event("School buses cancelled"), ["bus"]],
      "buses finds bus" => [event("New bus timetable"), ["buses"]],
      "gas finds gases" => [event("Science: gases"), ["gas"]],
      "campus finds campuses" => [event("Tour of both campuses"), ["campus"]],
      "choruses finds chorus" => [event("Chorus rehearsal"), ["choruses"]],
      "house finds houses" => [event("Houses for sport"), ["house"]],
      "creche finds creches" => [event("Creches closed"), ["creche"]],
      "creches finds creche" => [event("Creche open day"), ["creches"]],
      "lunch finds lunches" => [event("Sausage lunches"), ["lunch"]],
      "P&F finds P and F" => [event("P and F social"), ["P&F"]],
      "P and F finds P&F" => [event("P&F social"), ["P and F"]],
      "section name" => [event("Pancake Afternoon", section_name: "OOSH News"), ["oosh"]],
      "band" => [event("Band rehearsal"), ["band"]],
      "not massive" => [event("Massive book sale"), ["Mass"]],
      "not headband" => [event("Headband day"), ["band"]],
      "not words apart" => [event("Association General Meeting"), ["association meeting"]],
      "not the quote" => [event("Assembly", source_quote: "Followed by Mass"), ["Mass"]],
      "& matches nothing" => [event("P&C"), ["&", "and", "s"]]
    }
    expected = {
      "Mass finds Masses" => "Mass", "Masses finds Mass" => "masses", "meeting finds meetings" => "meeting",
      "service finds services" => "service", "bus finds buses" => "bus", "buses finds bus" => "buses",
      "campus finds campuses" => "campus", "choruses finds chorus" => "choruses", "house finds houses" => "house",
      "creche finds creches" => "creche", "creches finds creche" => "creches", "lunch finds lunches" => "lunch",
      "gas finds gases" => "gas", "P&F finds P and F" => "P&F", "P and F finds P&F" => "P and F",
      "section name" => "oosh", "band" => "band", "not massive" => nil, "not headband" => nil,
      "not words apart" => nil, "not the quote" => nil, "& matches nothing" => nil
    }

    expect(cases.transform_values { |record, hidden| hidden_by(record, hidden: hidden) }).to eq(expected)
  end

  it "shows what is in the calendar, typed in, or matched by a keep word in the title" do
    cases = {
      "in the calendar" => event("Mass", cal_event_id: "cal-1", sync_status: "synced"),
      "deleted from the calendar" => event("Mass", cal_event_id: "cal-1", sync_status: "detached"),
      "typed-in routine" => event("Mass", source: "manual"),
      "extracted routine" => event("Mass", source: "extracted"),
      "keep word" => event("Graduation Mass"),
      "keep word only in the section" => event("Mass", section_name: "Graduation")
    }

    results = cases.transform_values { |record| hidden_by(record, hidden: ["Mass"], keep: ["&", "graduation"]) }

    expect(results).to eq("in the calendar" => nil, "deleted from the calendar" => "Mass", "typed-in routine" => nil,
                          "extracted routine" => "Mass", "keep word" => nil, "keep word only in the section" => "Mass")
  end

  it "splits a list in order and leaves it whole with no hidden words" do
    list = [event("Mass"), event("Sports"), event("Band")]

    expect(described_class.split(list, hidden_words: [], keep_words: [])).to eq([list, []])
    expect(described_class.split(list, hidden_words: %w[band mass], keep_words: []))
      .to eq([[list[1]], [[list[0], "mass"], [list[2], "band"]]])
  end
end
