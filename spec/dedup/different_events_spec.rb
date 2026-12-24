# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_firestore"
require_relative "../support/duplicate_matcher_fixtures"
require_relative "../support/notice_deduplicator_context"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "../../lib/dedup/notice_deduplicator"
require_relative "../../lib/security/log_redactor"
require_relative "../../lib/store/firestore_repo"

# People can merge two cards in the app, but can't split one or bring back an
# event that was left out.
RSpec.describe "Keeping different events apart" do
  include_context "duplicate matcher fixtures"
  include_context "notice deduplicator"

  def event(title, **fields)
    { "title" => title, "start_date" => "2026-12-18" }.merge(fields.transform_keys(&:to_s))
  end

  def titles_in_one_newsletter(*events)
    run_matcher(fallback_matcher, events: events)[:events].map { |entry| entry[:event]["title"] }
  end

  def actions_against_saved(saved, incoming)
    saved = saved.merge("fingerprint" => "a" * 64)
    run_matcher(fallback_matcher, events: [incoming], existing_notices: [saved])[:events].map { |entry| entry[:action] }
  end

  def titles_after_clean_up(*events)
    events.each_with_index { |item, idx| seed_notice(idx.to_s, **item.transform_keys(&:to_sym)) }
    build_deduper(decisions_client: nil, enabled: false).run
    repo.list_notices.reject { |notice| notice[:status] == "merged" }.map { |notice| notice[:title] }
  end

  {
    "that one sentence announces" => [
      ["Presentation Assembly", "P&C Christmas Raffle Draw"],
      { source_quote: "On Friday 18 December we have our Presentation Assembly and the P&C Christmas Raffle draw." }
    ],
    "that one sentence announces in fewer words" => [
      ["Last Day of Term 4", "Free Dress Day"],
      { source_quote: "Friday 18 December is the last day of term and a free dress day for all students." }
    ],
    "whose titles each have a word of their own" => [
      ["Year 5 Boys Soccer Gala Day", "Year 5 Girls Soccer Gala Day"], {}
    ],
    "for different stages" => [["Public Speaking Final Stage 2", "Public Speaking Final Stage 3"], {}],
    "whose titles aren't in English" => [%w[家长会 运动会], {}],
    "whose titles are only partly in English" => [["Year 3 家长会", "Year 3 运动会"], {}],
    "whose titles have no words" => [["\u2764\uFE0F", "\u2600\uFE0F"], {}]
  }.each do |description, (titles, fields)|
    it "keeps two events #{description}" do
      first, second = titles.map { |title| event(title, **fields) }

      expect(titles_in_one_newsletter(first, second)).to eq(titles)
      expect(actions_against_saved(first, second)).to eq([:new]).or eq([:possible_duplicate])
      expect(titles_after_clean_up(first, second)).to match_array(titles)
    end
  end

  describe "when a general mention fits both" do
    let(:general) { event("Year 5 Soccer Gala Day") }
    let(:boys) { event("Year 5 Boys Soccer Gala Day", location: "North Oval") }
    let(:girls) { event("Year 5 Girls Soccer Gala Day", location: "South Oval") }

    it "keeps both, wherever the general one is in the newsletter" do
      [[general, boys, girls], [boys, general, girls], [girls, boys, general]].each do |events|
        places = run_matcher(fallback_matcher, events: events)[:events].map { |entry| entry[:event]["location"] }
        expect(places).to contain_exactly("North Oval", "South Oval")
      end
    end

    it "adds only one of them to a saved general event" do
      saved = general.merge("fingerprint" => "a" * 64, "status" => "approved")
      entries = run_matcher(fallback_matcher, events: [boys, girls], existing_notices: [saved])[:events]

      expect(entries.map { |entry| entry[:action] }).to eq(%i[merge possible_duplicate])
    end

    it "cleans up only one of them into a saved general event" do
      detailed = general.merge("start_time" => "09:00", "end_time" => "14:00", "location" => "Oval",
                               "action_required" => "Bring a hat")
      expect(titles_after_clean_up(detailed, boys, girls).size).to eq(2)
    end

    it "keeps the other one, however sure the AI is that it is the general one" do
      allow(decisions_client).to receive(:decide) do |questions:, **|
        questions.to_h do |key, question|
          picked = question[:type] == "choice" ? { "choice" => question[:criteria].invert[general["title"]] } : {}
          [key, { "noul" => 0.95, "confidence" => 0.95 }.merge(picked)]
        end
      end
      saved = general.merge("fingerprint" => "a" * 64, "status" => "approved")
      scanned = run_matcher(matcher, events: [boys, girls], existing_notices: [saved])[:events]
      [general, boys, girls].zip(%w[a b c]) do |item, char|
        seed_notice(char, **item.transform_keys(&:to_sym), status: char == "a" ? "approved" : "pending")
      end

      expect(scanned.map { |entry| entry[:action] }).to eq(%i[merge possible_duplicate])
      expect(build_deduper.run).to eq(expected_counts(merged: 1, flagged: 1))
      expect(repo.get_notice(fp("c"))).to include(status: "pending", location: "South Oval")
    end
  end

  describe "when a cancellation for one year group is already saved" do
    let(:off) { event("Swimming Carnival Cancelled", year_groups: ["Year 5"]) }

    [[], ["K-6"], ["Years 3-6"]].each do |years|
      it "keeps the event itself for #{years.first || "every child"}" do
        carnival = event("Swimming Carnival", year_groups: years)

        expect(actions_against_saved(off, carnival)).to eq([:possible_duplicate])
        expect(titles_after_clean_up(off, carnival)).to contain_exactly(off["title"], carnival["title"])
      end
    end

    [["Year 5", "Yr 5"], %w[Choir Choir], ["K-6", "Support Unit"]].each do |off_for, years|
      it "still merges the event for #{years} when it is off for #{off_for}" do
        off["year_groups"] = [off_for]
        carnival = event("Swimming Carnival", year_groups: [years])

        expect(actions_against_saved(off, carnival)).to eq([:merge])
        expect(titles_after_clean_up(off, carnival)).to eq([off["title"]])
      end
    end
  end

  it "keeps the quotes of two mentions that aren't in English" do
    first, second = %w[请带泳衣 八点到校].map { |quote| event("Swimming Carnival", source_quote: quote) }
    merged = run_matcher(fallback_matcher, events: [first, second])[:events].first[:event]

    expect(merged["mentions"].map { |mention| mention[:quote] }).to eq(%w[请带泳衣 八点到校])
  end

  it "still merges one event under a shorter, longer or different name" do
    quote = "Year 6 Farewell Dinner will be held in the hall on Friday 18 December from 6pm."

    [
      [event("Zone Swimming Carnival Trial"), event("Zone Swimming Carnival")],
      [event("Band Concert Semester 2"), event("Semester 2 Band Concert")],
      [event("Years 5 & 6 Camp Information Night"), event("Yr 5/6 Camp Information Night")],
      [event("家长会", location: "Hall"), event("家长会", location: "Library")],
      [event("Year 6 Farewell", source_quote: quote), event("Year 6 Farewell Dinner", source_quote: quote)],
      [event("Year 6 Farewell Dinner", source_quote: quote), event("Graduation Celebration", source_quote: quote)]
    ].each { |mentions| expect(titles_in_one_newsletter(*mentions).size).to eq(1), mentions.first["title"] }
  end

  describe "beside a weekly routine" do
    let(:sport) { { "title" => "Sport", "days_of_week" => ["FR"], "fingerprint" => "b" * 64 } }

    def kept?(item, *routines)
      run_matcher(fallback_matcher, events: [item], existing_routines: routines)[:events].any?
    end

    it "keeps a one-off event, and leaves out only a plain reminder" do
      expect(kept?(event("School Sports Day", location: "Athletics Track"), sport)).to be(true)
      expect(kept?(event("School Sports Day", start_time: "09:00"), sport)).to be(true)
      expect(kept?(event("School Sports Day", deadline: "2026-11-03"), sport)).to be(true)
      expect(kept?(event("Annual Sports Day"), sport)).to be(true)
      expect(kept?(event("Sport reminder"), sport)).to be(false)
    end

    it "keeps an event or routine for another group" do
      girls = { "title" => "Year 5 Girls Soccer Training Session", "days_of_week" => ["FR"], "fingerprint" => "c" * 64 }
      boys = girls.merge("title" => "Year 5 Boys Soccer Training Session").except("fingerprint")

      expect(kept?(event(boys["title"]), girls)).to be(true)
      expect(run_matcher(fallback_matcher, routines: [boys], existing_routines: [girls])[:routines].first[:action])
        .to eq(:new)
    end
  end
end
