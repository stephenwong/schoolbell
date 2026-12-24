# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/pipeline_context"
require_relative "../../../lib/dedup/notice_deduplicator"

RSpec.describe SchoolBell::Ingestion::Pipeline, "scanning several newsletters about one event" do
  include_context "with an ingestion pipeline"

  # Term dates are only known for the next few years.
  before { allow(Date).to receive(:today).and_return(Date.new(2026, 12, 9)) }

  def carnival(**fields)
    book_week_event.merge("title" => "Swimming Carnival", "start_date" => "2026-12-10", "start_time" => "09:00",
                          "location" => "Hall").merge(fields.transform_keys(&:to_s))
  end

  def scan(heading, *events, newsletter_date: nil, routines: [])
    allow(extraction_client).to receive(:extract).and_return(
      "newsletter_title" => "News", "newsletter_date" => newsletter_date, "events" => events, "routines" => routines
    )
    pipeline.ingest("<html><body><h1>Newsletter #{heading}</h1><p>News for #{heading}</p></body></html>",
                    source_url: source_url, force_retry: true)
  end

  def cards
    repo.list_notices.map { |notice| notice.values_at(:title, :start_time, :location) }
  end

  it "keeps a later correction when an earlier newsletter is scanned afterwards" do
    scan("30 November 2026", carnival)
    scan("7 December 2026", carnival(start_time: "10:00", location: "Aquatic Centre", year_groups: []))
    moved = repo.list_notices.find { |notice| notice[:start_time] == "10:00" }
    repo.merge_notice_into(repo.list_notices.find { |notice| notice != moved }[:fingerprint], moved[:fingerprint])

    scan("30 November 2026", carnival)

    expect(cards).to eq([["Swimming Carnival", "10:00", "Aquatic Centre"]])
  end

  it "still takes a correction under the other event's name after a clean-up, where nobody chose a detail" do
    sports = carnival(title: "Sports Day", location: "Oval", deadline: "2026-12-08")
    scan("30 November 2026", carnival(deadline: "2026-12-07"), sports)
    renamed = repo.list_notices.find { |notice| notice[:title] == "Sports Day" }
    repo.update_notice_fields(renamed[:fingerprint], title: "Swimming Carnival")
    expect(SchoolBell::Dedup::NoticeDeduplicator.new(repo: repo).run).to include(merged: 1)

    scan("7 December 2026", sports.merge("deadline" => "2026-12-09"))

    expect(cards).to eq([["Swimming Carnival", "09:00", "Oval"]])
    expect(repo.list_notices.first).to include(deadline: "2026-12-09")
  end

  [["30 November 2026", "7 December 2026"], ["Term 4 Week 8", "Term 4 Week 9"]].each do |earlier, later|
    it "keeps a later correction to the same event, in newsletters headed #{earlier} and #{later}" do
      scan(later, carnival(start_time: nil, location: "Aquatic Centre"))
      scan(earlier, carnival)

      expect(cards).to eq([["Swimming Carnival", "09:00", "Aquatic Centre"]])
    end
  end

  it "keeps a later correction when only the text of each newsletter prints its date" do
    scan("from the Principal", carnival(location: "Aquatic Centre"), newsletter_date: "2026-12-07")
    scan("from the office", carnival, newsletter_date: "2026-11-30")

    expect(cards).to eq([["Swimming Carnival", "09:00", "Aquatic Centre"]])
  end

  it "keeps a routine's newer days when an earlier newsletter of the same term is scanned again" do
    library = { "title" => "Library Day", "year_groups" => ["Year 3"], "confidence" => 0.9 }
    [["30 November 2026", %w[MO WE]], ["7 December 2026", ["WE"]], ["30 November 2026", %w[MO WE]]]
      .each { |heading, days| scan(heading, routines: [library.merge("days_of_week" => days)]) }

    expect(repo.list_routines.map { |routine| routine[:days_of_week] }).to eq([["WE"]])
  end

  it "keeps the time and place a parent chose when merging, and doesn't bring the other event back" do
    sports = carnival(title: "Sports Day", start_time: "11:00", location: "Oval")
    scan("30 November 2026", carnival, sports)
    kept, other = repo.list_notices.sort_by { |notice| notice[:start_time] }
    repo.merge_notice_into(other[:fingerprint], kept[:fingerprint])

    scan("30 November 2026", carnival, sports)
    scan("7 December 2026", sports.merge("deadline" => "2026-12-08", "location" => "Top Oval"))

    expect(cards).to eq([["Swimming Carnival", "09:00", "Hall"]])
    expect(repo.list_notices.first).to include(deadline: "2026-12-08")
  end

  it "takes a correction under the merged event's name, for a detail nobody had to choose between" do
    sports = carnival(title: "Sports Day", deadline: "2026-12-08")
    scan("30 November 2026", carnival(location: nil), sports)
    merged, kept = repo.list_notices.partition { |notice| notice[:title] == "Sports Day" }.map(&:first)
    repo.merge_notice_into(merged[:fingerprint], kept[:fingerprint])
    repo.update_notice_sync(kept[:fingerprint], status: "approved", cal_event_id: "gcal-1", sync_status: "synced")

    scan("7 December 2026", sports.merge("deadline" => "2026-12-04", "location" => "Top Oval"))

    expect(repo.list_notices.size).to eq(1)
    expect(repo.list_notices.first).to include(title: "Swimming Carnival", deadline: "2026-12-04",
                                               location: "Top Oval", details_updated: true)
  end

  describe "after a parent merged Sports Day into the Swimming Carnival" do
    let(:sports) { carnival(title: "Sports Day", deadline: "2026-12-08") }

    def scan_and_merge(kept)
      scan("30 November 2026", kept, sports)
      ids = repo.list_notices.to_h { |notice| notice.values_at(:title, :fingerprint) }
      repo.merge_notice_into(ids["Sports Day"], ids["Swimming Carnival"])
    end

    it "takes a correction to the same newsletter, for a detail that only Sports Day gave" do
      scan_and_merge(carnival)
      scan("30 November 2026", carnival, sports.merge("deadline" => "2026-12-04"))

      expect(repo.list_notices).to contain_exactly(include(deadline: "2026-12-04"))
    end

    it "goes by what a newsletter says about the kept event when it lists both, in any order" do
      kept = carnival(deadline: "2026-12-08")
      scan_and_merge(kept)
      both = [kept, sports.merge("deadline" => "2026-12-04")]
      ["7 December 2026", "without a date"].product([both, both.reverse]).each do |heading, events|
        scan(heading, *events)
        expect(repo.list_notices).to contain_exactly(include(deadline: "2026-12-08"))
      end
    end

    it "takes a new last day when the newsletter names only the first day of the kept event" do
      scan_and_merge(carnival(end_date: "2026-12-11"))
      scan("7 December 2026", carnival(end_date: "2026-12-10"), sports.merge("end_date" => "2026-12-12"))

      expect(repo.list_notices).to contain_exactly(include(end_date: "2026-12-12"))
    end
  end
end
