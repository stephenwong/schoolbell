# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/fake_firestore_context"
require_relative "../../../lib/store/routine_store"

RSpec.describe SchoolBell::Store::RoutineStore, "saving the same routine again" do
  include_context "fake firestore"
  let(:routines) { described_class.new(client: fake_client, prefix: "test_") }
  let(:term_three) do
    { title: "Library Day", year_groups: ["Year 3"], days_of_week: ["TU"], effective_label: "Term 3",
      start_date: "2026-07-21", end_date: "2026-09-25" }
  end
  let(:term_four) { term_three.merge(effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18") }

  before { routines.upsert("fp-1", term_three) }

  def add_to_calendar
    routines.update_sync("fp-1", status: "synced", sync_status: "synced", cal_event_id: "gcal-1")
  end

  it "keeps its title and dates, and adds new year groups" do
    saved = routines.upsert("fp-1", term_three.merge(title: "Library", year_groups: ["Year 4"],
                                                     effective_label: "Term 3, Week 2", start_date: "2026-07-28",
                                                     end_date: "2026-09-18"))

    expect(saved).to include(term_three.merge(year_groups: ["Year 3", "Year 4"]))
  end

  it "isn't brought back without its days when it was deleted during a scan" do
    routines.delete("fp-1")

    expect(routines.upsert("fp-1", term_three.merge(days_of_week: []))).to be_nil
    expect(routines.get("fp-1")).to be_nil
  end

  it "combines year groups the way events do" do
    expect(routines.upsert("fp-1", term_three.merge(year_groups: ["Yr 3"]))[:year_groups]).to eq(["Year 3"])

    routines.upsert("fp-2", term_three.merge(year_groups: []))
    expect(routines.upsert("fp-2", term_three)[:year_groups]).to eq([])
    expect(routines.upsert("fp-1", term_three.merge(year_groups: []))[:year_groups]).to eq([])
  end

  it "stops asking for a review once it is added" do
    routines.upsert("fp-1", term_three.merge(needs_review: true))

    expect(add_to_calendar[:needs_review]).to be(false)
    expect(routines.upsert("fp-1", term_three.merge(needs_review: true))[:needs_review]).to be(false)
  end

  it "stops asking for a review of one that an earlier version added with the mark still on" do
    routines.upsert("fp-2", term_three.merge(status: "synced", sync_status: "synced", needs_review: true))

    expect(routines.upsert("fp-2", term_three.merge(needs_review: false))[:needs_review]).to be(false)
  end

  it "fills in details that were missing" do
    routines.upsert("fp-2", { title: "Band", days_of_week: ["MO"], effective_label: "", end_date: nil })

    saved = routines.upsert("fp-2", { title: "Band", days_of_week: ["MO"], effective_label: "Term 3",
                                      start_date: "2026-07-20", end_date: "2026-09-25" })

    expect(saved).to include(effective_label: "Term 3", start_date: "2026-07-20", end_date: "2026-09-25")
  end

  describe "everything a parent changed or cleared" do
    let(:changes) do
      { title: "Library (bring bag)", year_groups: ["Year 2"], days_of_week: ["WE"], effective_label: nil,
        start_date: "2026-07-29", end_date: nil, reminder_time: "06:30" }
    end

    it "stays when the newsletter is scanned again" do
      routines.update_fields("fp-1", term_three.merge(changes))

      expect(routines.upsert("fp-1", term_three)).to include(changes)
    end

    it "stays in the next term too, apart from the finished term's dates" do
      routines.update_fields("fp-1", term_three.merge(changes, effective_label: "Weeks 2 to 5", end_date: "2026-08-14"))

      saved = routines.upsert("fp-1", term_four)

      expect(saved).to include(changes.slice(:title, :year_groups, :days_of_week, :reminder_time))
      expect(saved).to include(term_four.slice(:effective_label, :start_date, :end_date))
      expect(routines.upsert("fp-1", term_four.merge(start_date: "2026-10-13"))).to include(start_date: "2026-10-12")
    end
  end

  it "keeps dates a parent moved to an earlier term, until that term is over" do
    routines.upsert("fp-2", term_four)
    routines.update_fields("fp-2", term_three)

    expect(routines.upsert("fp-2", term_four, now: Time.local(2026, 9, 25, 12).utc)).to include(term_three)
    expect(routines.upsert("fp-2", term_four, now: Time.local(2026, 9, 26, 12).utc)).to include(term_four)
  end

  it "goes by the family's own date, not the one in UTC, on the morning after a term" do
    ENV["TZ"] = "Australia/Sydney"
    routines.upsert("fp-2", term_four)
    routines.update_fields("fp-2", term_three)

    expect(routines.upsert("fp-2", term_four, now: Time.local(2026, 9, 26, 8).utc)).to include(term_four)
  end

  it "keeps what a parent typed for a routine they added, and fills in what they left out" do
    typed = routines.create({ title: "Library day", year_groups: ["Year 3"], days_of_week: ["TH"],
                              start_date: "2026-08-04", reminder_time: "07:30", evening_time: "none" })

    saved = routines.upsert(typed[:fingerprint], term_three)

    expect(saved).to include(title: "Library day", days_of_week: ["TH"], start_date: "2026-08-04",
                             evening_time: "none", end_date: "2026-09-25", effective_label: "Term 3")
  end

  it "takes nothing from the next term while the dates a parent typed are still running" do
    typed = { title: "Library Day", days_of_week: ["TU"], start_date: "2026-08-04", end_date: "2026-09-22" }
    [typed, typed.except(:end_date)].each do |routine|
      id = routines.create(routine)[:fingerprint]

      expect(routines.upsert(id, term_four, now: Time.utc(2026, 9, 10))).to include(
        start_date: "2026-08-04", end_date: routine[:end_date], effective_label: nil
      )
      expect(routines.upsert(id, term_four, now: Time.local(2026, 9, 26, 12).utc)).to include(
        term_four.slice(:start_date, :end_date, :effective_label)
      )
    end
  end

  it "moves on to later weeks of the same term" do
    routines.upsert("fp-1", term_four.merge(effective_label: "Weeks 1 to 4", end_date: "2026-11-06"))
    later = { effective_label: "Weeks 5 to 10", start_date: "2026-11-09", end_date: "2026-12-18" }

    expect(routines.upsert("fp-1", term_four.merge(later))).to include(later)
  end

  it "never takes a parent's pattern away, in this term or a later one" do
    pattern = { repeats: "fortnightly", month_week: nil, fortnight_from: "2026-07-20" }
    routines.update_fields("fp-1", pattern)
    add_to_calendar

    expect(routines.upsert("fp-1", term_three)).to include(pattern.merge(status: "synced"))
    expect(routines.upsert("fp-1", term_four)).to include(pattern.merge(status: "pending"))
  end

  describe "in a later term" do
    it "moves to the new dates and goes back to To review, so its calendar copy gets updated" do
      add_to_calendar

      expect(routines.upsert("fp-1", term_four)).to include(
        term_four.merge(status: "pending", sync_status: "unsynced", cal_event_id: "gcal-1")
      )
    end

    it "asks for a review of new dates the AI was not sure about, even after an earlier add" do
      add_to_calendar

      expect(routines.upsert("fp-1", term_four.merge(needs_review: true))).to include(
        status: "pending", needs_review: true
      )
      add_to_calendar
      expect(routines.upsert("fp-1", term_four.merge(days_of_week: ["TH"], needs_review: true))).to include(
        status: "pending", needs_review: true
      )
    end

    it "drops the finished term's end date and label when the new ones are not known" do
      saved = routines.upsert("fp-1", { title: "Library Day", days_of_week: ["TU"], start_date: "2026-11-17" })

      expect(saved).to include(start_date: "2026-11-17", end_date: nil, effective_label: nil)
    end

    it "runs again when the news gives only its last day" do
      add_to_calendar
      until_december = { title: "Library Day", days_of_week: ["TU"], end_date: "2026-12-15" }

      expect(routines.upsert("fp-1", until_december, now: Time.utc(2026, 11, 5))).to include(
        start_date: nil, end_date: "2026-12-15", effective_label: nil, status: "pending", sync_status: "unsynced"
      )
    end

    it "keeps the first day of a routine that isn't over when the news gives only a later last day" do
      until_march = { title: "Library Day", days_of_week: ["TU"], end_date: "2027-03-09" }

      [term_four, term_four.except(:effective_label, :end_date)].each_with_index do |routine, index|
        routines.upsert("fp-#{index + 2}", routine)
        expect(routines.upsert("fp-#{index + 2}", until_march, now: Time.utc(2026, 9, 17))).to include(
          start_date: "2026-10-12", end_date: "2027-03-09", effective_label: nil
        )
      end
    end

    it "keeps an earlier last day that a parent typed when the news gives the end of the same term" do
      routines.update_fields("fp-1", { end_date: "2026-08-14" })

      saved = routines.upsert("fp-1", term_three.except(:start_date), now: Time.utc(2026, 8, 20))

      expect(saved).to include(start_date: "2026-07-21", end_date: "2026-08-14")
    end

    it "ignores an older newsletter that is scanned again afterwards" do
      routines.upsert("fp-1", term_four)
      add_to_calendar

      expect(routines.upsert("fp-1", term_three.merge(days_of_week: ["TH"]))).to include(
        term_four.merge(status: "synced", sync_status: "synced")
      )
    end

    it "leaves a skipped routine skipped" do
      routines.update_sync("fp-1", status: "skipped")

      expect(routines.upsert("fp-1", term_four)).to include(status: "skipped", start_date: "2026-10-12")
    end

    it "remembers that the calendar copy of a skipped routine has the old dates" do
      add_to_calendar
      routines.update_sync("fp-1", status: "skipped")

      expect(routines.upsert("fp-1", term_four)).to include(status: "skipped", sync_status: "unsynced")
    end
  end

  describe "when it was saved without an end date" do
    let(:start_only) { { title: "Library Day", days_of_week: ["TU"], start_date: "2026-10-13" } }

    before { routines.upsert("fp-2", start_only) }

    it "takes both dates from a later term, not only the end" do
      term_one = term_four.merge(effective_label: "Term 1", start_date: "2027-02-03", end_date: "2027-04-09")

      expect(routines.upsert("fp-2", term_one)).to include(term_one.slice(:effective_label, :start_date, :end_date))
    end

    it "takes nothing from a term that ended before it starts" do
      expect(routines.upsert("fp-2", term_three)).to include(
        start_date: "2026-10-13", end_date: nil, effective_label: nil
      )
    end

    it "carries on into the next term when a parent removed the end" do
      routines.upsert("fp-3", term_four)
      routines.update_fields("fp-3", term_four.merge(end_date: nil))

      saved = routines.upsert("fp-3", term_four.merge(start_date: "2027-02-03", end_date: "2027-04-09"))

      expect(saved).to include(start_date: "2026-10-12", end_date: nil)
    end
  end

  describe "after a mention the AI was not sure about" do
    let(:unsure) { term_three.merge(start_date: "2026-07-28", end_date: "2026-08-14", needs_review: true) }
    let(:sure) { term_three.merge(needs_review: false) }

    before { routines.upsert("fp-2", unsure) }

    it "keeps asking for a review until a sure mention repeats its dates" do
      expect(routines.upsert("fp-2", sure)).to include(end_date: "2026-08-14", needs_review: true)
      expect(routines.upsert("fp-2", sure.merge(days_of_week: ["TH"]))).to include(needs_review: true)
      expect(routines.upsert("fp-2", unsure.merge(needs_review: false))).to include(needs_review: false)
    end

    it "stops asking when a parent has corrected its dates, or a later term has replaced them" do
      routines.update_fields("fp-2", unsure.merge(start_date: "2026-07-22", end_date: "2026-09-15"))
      expect(routines.upsert("fp-2", sure)).to include(end_date: "2026-09-15", needs_review: false)

      routines.upsert("fp-3", unsure)
      expect(routines.upsert("fp-3", term_four.merge(needs_review: false))).to include(needs_review: false)
    end
  end

  it "goes back to To review when the newsletter moves it to another day" do
    add_to_calendar

    expect(routines.upsert("fp-1", term_three.merge(days_of_week: ["TH"]))).to include(
      days_of_week: ["TH"], status: "pending", sync_status: "unsynced", cal_event_id: "gcal-1"
    )
  end

  it "takes new days from a later or undated newsletter, but not from an older one" do
    days_after = lambda do |day, **issue|
      routines.upsert("fp-1", term_three.merge(days_of_week: [day], **issue))[:days_of_week]
    end

    expect(days_after.call("WE", issued_on: "2026-08-10")).to eq(["WE"])
    add_to_calendar
    2.times { expect(days_after.call("TU", issued_on: "2026-08-03")).to eq(["WE"]) }
    expect(routines.get("fp-1")).to include(status: "synced")
    expect(days_after.call("TH", issued_on: "2026-08-17")).to eq(["TH"])
    expect(days_after.call("FR")).to eq(["FR"])
    expect(days_after.call("WE", issued_on: "2026-08-10")).to eq(["FR"])
  end

  it "goes back to To review when a newsletter gives the end it was added without" do
    routines.upsert("fp-2", { title: "Library Day", days_of_week: ["TU"], start_date: "2026-10-13" })
    routines.update_sync("fp-2", status: "synced", sync_status: "synced", cal_event_id: "gcal-2")

    expect(routines.upsert("fp-2", term_four)).to include(
      start_date: "2026-10-13", end_date: "2026-12-18", status: "pending", sync_status: "unsynced"
    )
  end

  it "stays in the calendar when nothing in it changed" do
    add_to_calendar

    expect(routines.upsert("fp-1", term_three)).to include(status: "synced", sync_status: "synced")
    expect(routines.upsert("fp-1", term_three.merge(days_of_week: []))).to include(days_of_week: ["TU"],
                                                                                   status: "synced")
  end
end
