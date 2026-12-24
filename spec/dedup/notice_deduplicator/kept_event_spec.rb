# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/dedup/notice_deduplicator"
require_relative "../../../lib/security/log_redactor"
require_relative "../../../lib/store/firestore_repo"
require_relative "../../support/notice_deduplicator_context"

# After a merge, later copies are compared with the event that was really kept.
RSpec.describe SchoolBell::Dedup::NoticeDeduplicator do
  include_context "notice deduplicator"

  let(:without_ai) { build_deduper(decisions_client: nil) }

  # The AI's answer for each title: [the title it picks, how sure it is].
  def answer_with(picks)
    allow(decisions_client).to receive(:decide) do |input:, questions:, **|
      titles = input[:pending_events].to_h { |event| [event[:id], event[:title]] }
      questions.to_h do |key, question|
        pick, confidence = picks[titles[key.delete_suffix("_dup")]]
        [key, { "choice" => question[:criteria].invert[pick] || "new_item", "confidence" => confidence || 0.9 }]
      end
    end
  end

  def statuses(*chars)
    chars.map { |char| repo.get_notice(fp(char))[:status] }
  end

  describe "a chain of copies" do
    before do
      seed_notice("a", title: "Athletics Carnival", start_time: "09:00", status: "approved")
      seed_notice("b", title: "Track and Field", location: "Oval")
      seed_notice("c", title: "House Races", start_time: "13:00")
      answer_with("Track and Field" => ["Athletics Carnival", 0.95], "House Races" => ["Track and Field", 0.95])
    end

    it "keeps an event at another time than the event at the end of the chain" do
      expect(build_deduper.run).to eq(expected_counts(merged: 1, flagged: 1))
      expect(statuses("a", "b", "c")).to eq(%w[approved merged pending])
    end

    it "names the kept event in the warning, not the copy that has gone" do
      build_deduper.run
      expect(repo.get_notice(fp("c"))).to include(
        possible_duplicate_of: fp("a"), possible_duplicate_title: "Athletics Carnival"
      )
    end
  end

  describe "two year groups in different rooms, and a general event" do
    let(:evening) { { title: "Parent Information Evening", start_time: "18:00" } }
    let(:rooms) { repo.list_notices.map { |notice| notice[:location] } }

    before do
      seed_notice("b", **evening, year_groups: ["Year 3"], location: "Library")
      seed_notice("c", **evening, year_groups: ["Year 5"], location: "School Hall")
    end

    %w[approved pending].each do |status|
      it "keeps both rooms however often it runs, when the general one is #{status}" do
        seed_notice("a", **evening, status: status)

        expect(without_ai.run).to eq(expected_counts(merged: 1, flagged: 1))
        expect(without_ai.run).to eq(expected_counts(flagged: 1))
        expect(rooms).to contain_exactly("Library", "School Hall")
      end
    end

    it "keeps both rooms when the AI is sure that they are one event" do
      answer_with("Parent Information Evening" => ["Parent Information Evening", 0.95])

      expect(build_deduper.run).to eq(expected_counts(flagged: 1))
      expect(rooms).to contain_exactly("Library", "School Hall")
    end
  end

  describe "boys' and girls' events, and a general one that the boys' has joined" do
    let(:places) { repo.list_notices.map { |notice| notice[:location] } }

    before do
      seed_notice("a", title: "Year 5 Soccer Gala Day", location: "North Oval")
      answer_with("Year 5 Girls Soccer Gala Day" => ["Year 5 Soccer Gala Day", 0.95],
                  "Year 5 Soccer Gala Day" => ["Year 5 Girls Soccer Gala Day", 0.95])
    end

    # The event that says more is the one that others are merged into.
    { "general" => {}, "girls'" => { start_time: "09:00" } }.each do |first, details|
      it "keeps both places after a scan flagged the girls', when the #{first} one is compared first" do
        seed_notice("c", title: "Year 5 Girls Soccer Gala Day", location: "South Oval",
                         possible_duplicate_of: fp("a"), **details)

        2.times { expect(without_ai.run).to eq(expected_counts(flagged: 1)) }
        expect(build_deduper.run).to eq(expected_counts(flagged: 1))
        expect(places).to contain_exactly("North Oval", "South Oval")
      end
    end
  end

  # Year 5's room had joined the event for both years when the scan flagged Year 6's.
  ["Parent Information Evening", "Interviews"].each do |title|
    { "both years'" => {}, "Year 6's" => { deadline: "2026-12-10" } }.each do |first, details|
      it "keeps both rooms of #{title} after a scan flagged one, when #{first} is compared first" do
        seed_notice("a", title: title, year_groups: ["Years 5-6"], location: "Library")
        seed_notice("b", title: title, year_groups: ["Year 6"], location: "School Hall",
                         possible_duplicate_of: fp("a"), **details)
        answer_with(title => [title, 0.95])

        2.times { expect(without_ai.run).to eq(expected_counts(flagged: 1)) }
        expect(build_deduper.run).to eq(expected_counts(flagged: 1))
        expect(statuses("a", "b")).to eq(%w[pending pending])
      end
    end
  end

  it "leaves a girls' event that was flagged to the parent, also when it names no place" do
    seed_notice("a", title: "Year 5 Soccer Gala Day", location: "North Oval")
    seed_notice("b", title: "Year 5 Girls Soccer Gala Day", possible_duplicate_of: fp("a"))

    2.times { expect(without_ai.run).to eq(expected_counts(flagged: 1)) }
  end

  # Without Gemini, a scan flags Year 6's event as like Year 5's. Then one for both years joins Year 5's.
  it "merges a possible duplicate with the same name, day and place once the years fit" do
    seed_notice("a", title: "Swimming Carnival", year_groups: ["Years 5-6"], location: "Pool")
    seed_notice("b", title: "Swimming Carnival", year_groups: ["Year 6"], location: "Pool",
                     possible_duplicate_of: fp("a"))

    expect(without_ai.run).to eq(expected_counts(merged: 1))
  end

  it "leaves a possible duplicate in another place to the parent, however sure the AI is" do
    seed_notice("a", title: "Gala Day", location: "North Oval")
    seed_notice("b", title: "Year 5 Girls Gala Day", location: "South Oval", possible_duplicate_of: fp("a"))
    answer_with("Year 5 Girls Gala Day" => ["Gala Day", 0.95], "Gala Day" => ["Year 5 Girls Gala Day", 0.95])

    2.times { expect(build_deduper.run).to eq(expected_counts(flagged: 1)) }
    expect(repo.list_notices.map { |notice| notice[:location] }).to contain_exactly("North Oval", "South Oval")
  end

  it "lets the AI merge a possible duplicate that the plain rules couldn't settle" do
    seed_notice("a", title: "Zone Athletics Carnival Gala", status: "approved")
    seed_notice("b", title: "Zone Athletics")
    expect(without_ai.run).to eq(expected_counts(flagged: 1))

    answer_with("Zone Athletics" => ["Zone Athletics Carnival Gala", 0.95])
    expect(build_deduper.run).to eq(expected_counts(merged: 1))
  end

  it "lets the AI merge two years' cards for one event, which the plain rules only flag" do
    seed_notice("a", title: "Swimming Carnival", year_groups: ["Year 5"], status: "approved")
    seed_notice("b", title: "Swimming Carnival", year_groups: ["Year 6"])
    expect(without_ai.run).to eq(expected_counts(flagged: 1))

    answer_with("Swimming Carnival" => ["Swimming Carnival", 0.95])
    expect(build_deduper.run).to eq(expected_counts(merged: 1))
  end

  it "keeps other years in another room apart, however sure the AI is" do
    evening = { title: "Parent Information Evening", start_time: "18:00" }
    seed_notice("a", **evening, year_groups: ["Year 3"], location: "Library")
    seed_notice("b", **evening, year_groups: ["Year 4"], location: "School Hall")
    answer_with("Parent Information Evening" => ["Parent Information Evening", 0.95])

    expect(build_deduper.run).to eq(expected_counts(flagged: 1))
    expect(repo.list_notices.map { |notice| notice[:location] }).to contain_exactly("Library", "School Hall")
  end

  describe "a place that a parent typed on the copy that says less" do
    let(:places) { repo.list_notices.map { |notice| notice[:location] } }

    def run_with(kept_place, title: "Swimming Carnival")
      seed_notice("a", title: "Swimming Carnival", start_time: "09:00", location: kept_place)
      seed_notice("b", title: title, location: "Oval")
      repo.update_notice_fields(fp("b"), location: "Aquatic Centre")
      answer_with("Pool Races" => ["Swimming Carnival", 0.95])
      build_deduper.run
    end

    ["Swimming Carnival", "Annual Swimming Carnival", "Pool Races"].each do |title|
      it "asks before losing it, when that copy is called #{title}" do
        expect(run_with("Oval", title: title)).to eq(expected_counts(flagged: 1))
        expect(places).to contain_exactly("Oval", "Aquatic Centre")
      end
    end

    [nil, "Aquatic Centre"].each do |kept_place|
      it "still merges them when the other place is #{kept_place.inspect}" do
        expect(run_with(kept_place)).to eq(expected_counts(merged: 1))
        expect(places).to eq(["Aquatic Centre"])
      end
    end
  end

  it "merges two copies of a second session, even when the title is one word" do
    seed_notice("a", title: "Assembly", start_time: "09:00")
    seed_notice("b", title: "Assembly", start_time: "11:00")
    seed_notice("c", title: "Assembly", start_time: "11:00")

    expect(without_ai.run).to eq(expected_counts(merged: 1, flagged: 1))
    expect(repo.list_notices.map { |notice| notice[:start_time] }).to contain_exactly("09:00", "11:00")
  end

  it "keeps the copy that is in Google Calendar when another one says more" do
    seed_notice("a", title: "Swimming Carnival", cal_event_id: "cal-1", sync_status: "synced")
    seed_notice("b", title: "Swimming Carnival", start_time: "09:00", location: "Aquatic Centre")

    expect(without_ai.run).to eq(expected_counts(merged: 1))
    expect(repo.list_notices).to contain_exactly(
      include(fingerprint: fp("a"), cal_event_id: "cal-1", start_time: "09:00", location: "Aquatic Centre")
    )
  end
end
