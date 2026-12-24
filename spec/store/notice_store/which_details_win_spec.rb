# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/notice_store_context"

RSpec.describe SchoolBell::Store::NoticeStore, "choosing between two mentions' details" do
  include_context "with a notice store"

  let(:carnival) do
    { title: "Swimming Carnival", start_date: "2026-11-12", start_time: "09:00", location: "Pool",
      year_groups: ["Year 5"] }
  end

  def save(id = "fp-kept", **attrs)
    notices.upsert(id, carnival.merge(attrs))
  end

  def add_to_calendar(id = "fp-kept")
    approve_notice(id, cal_event_id: "gcal-1")
  end

  describe "when a parent merged one event into another" do
    let(:repeat) do
      { start_time: "11:00", end_time: "12:00", location: "Oval", deadline: "2026-11-02", source_quote: "At the oval",
        year_groups: [], newsletter_sha256: "sha-2" }
    end

    # The older one was merged before the app remembered which details were chosen.
    before do
      save(newsletter_sha256: "sha-1")
      save("fp-older", status: "merged", merged_into: "fp-kept")
    end

    it "keeps the time, place and years the parent chose, and only fills in blanks" do
      kept = { start_time: "09:00", end_time: nil, location: "Pool", deadline: "2026-11-02", year_groups: ["Year 5"],
               newsletter_sha256s: %w[sha-1 sha-2] }
      expect(notices.fill_blanks("fp-older", carnival.merge(repeat))).to include(kept)

      save("fp-gone", **repeat)
      notices.merge_into("fp-gone", "fp-kept")
      expect(notices.upsert("fp-gone", carnival.merge(repeat))).to include(
        fingerprint: "fp-kept", start_time: "09:00", end_time: nil, location: "Pool"
      )
    end

    it "keeps the start time when a later repeat of the merged event is the first to give one" do
      save("fp-gone", start_time: nil)
      notices.merge_into("fp-gone", "fp-kept")
      expect(notices.upsert("fp-gone", carnival.merge(start_time: "11:00"))[:start_time]).to eq("09:00")
    end

    it "remembers the choices of two merges in a row" do
      save("fp-first", location: "Oval")
      save("fp-second", location: "Pool", deadline: "2026-11-02")
      notices.merge_into("fp-first", "fp-second")
      notices.update_fields("fp-kept", carnival.merge(deadline: "2026-11-04"))
      notices.merge_into("fp-second", "fp-kept")
      expect(notices.upsert("fp-first", carnival.merge(location: "Oval"))[:location]).to eq("Pool")
    end

    it "calls an added event updated only when something was filled in" do
      add_to_calendar
      without_deadline = carnival.merge(repeat, deadline: nil)
      expect(notices.fill_blanks("fp-older", without_deadline)[:details_updated]).to be(false)
      expect(notices.fill_blanks("fp-older", carnival.merge(repeat))[:details_updated]).to be(true)
    end

    it "keeps a parent's edits, also where they cleared a detail" do
      notices.update_fields("fp-kept", carnival.merge(location: nil))
      expect(notices.fill_blanks("fp-older", carnival.merge(repeat))[:location]).to be_nil
    end

    it "takes every correction again when the merged event has come back as its own card" do
      save("fp-back")
      expect(notices.fill_blanks("fp-back", carnival.merge(repeat))).to include(fingerprint: "fp-back",
                                                                                location: "Oval")
    end
  end

  describe "when a later newsletter changes the last day" do
    let(:camp) { { title: "Year 5 Camp", start_date: "2026-11-10", end_date: "2026-11-12" } }

    before { notices.upsert("fp-camp", camp.merge(issued_on: "2026-10-12")) }

    def last_day_after(end_date, issued_on, **attrs)
      notices.upsert("fp-camp", camp.merge(end_date: end_date, issued_on: issued_on, **attrs))[:end_date]
    end

    it "takes the new one, and marks an added event as updated" do
      add_to_calendar("fp-camp")
      expect(last_day_after("2026-11-13", "2026-10-19")).to eq("2026-11-13")
      expect(notices.get("fp-camp")).to include(details_updated: true)
      expect(last_day_after("2026-11-11", "2026-10-26")).to eq("2026-11-11")
    end

    it "keeps it when the mention is older, names one day, or starts on another day" do
      expect(last_day_after("2026-11-13", "2026-10-05")).to eq("2026-11-12")
      expect(last_day_after(nil, "2026-10-19")).to eq("2026-11-12")
      expect(last_day_after("2026-11-10", "2026-10-19")).to eq("2026-11-12")
      expect(last_day_after("2026-11-13", "2026-10-19", start_date: "2026-11-11")).to eq("2026-11-12")
    end

    { "one day" => %w[2026-11-10 2026-11-13], "another last day" => %w[2026-11-11 2026-11-12] }
      .each do |description, (merged_end, expected)|
      it "ends on #{expected} when it comes under the name of a merged event that gave #{description}" do
        outdoor = camp.merge(title: "Outdoor Education", end_date: merged_end)
        notices.upsert("fp-outdoor", outdoor)
        notices.merge_into("fp-outdoor", "fp-camp")

        repeat = notices.upsert("fp-outdoor", outdoor.merge(end_date: "2026-11-13", issued_on: "2026-10-19"))
        expect(repeat).to include(fingerprint: "fp-camp", end_date: expected)
      end
    end

    it "keeps the one a parent typed" do
      notices.update_fields("fp-camp", camp.merge(end_date: "2026-11-14"))
      expect(last_day_after("2026-11-13", "2026-10-19")).to eq("2026-11-14")
    end
  end

  describe "when an older newsletter is scanned after a later one" do
    before do
      save(issued_on: "2026-10-12")
      save(issued_on: "2026-10-19", start_time: "10:00", location: "Aquatic Centre")
    end

    it "keeps what the later one corrected" do
      again = save(issued_on: "2026-10-12", end_time: "14:00", deadline: "2026-11-02")
      expect(again).to include(start_time: "10:00", end_time: nil, location: "Aquatic Centre", deadline: "2026-11-02")
    end

    it "still takes a corrected page for a detail that the later one didn't mention" do
      save(issued_on: "2026-10-12", deadline: "2026-11-02")
      save(issued_on: "2026-10-26", deadline: nil)
      expect(save(issued_on: "2026-10-12", deadline: "2026-11-04")[:deadline]).to eq("2026-11-04")
    end

    it "keeps the correction when the latest newsletter doesn't mention that detail" do
      save(issued_on: "2026-10-26", location: nil)
      expect(save(issued_on: "2026-10-12")[:location]).to eq("Aquatic Centre")
    end

    it "takes the latest scan when a newsletter prints no date, or the same date" do
      expect(save(issued_on: "2026-10-19", start_time: "10:30")[:start_time]).to eq("10:30")
      expect(save(issued_on: nil, start_time: "11:00")[:start_time]).to eq("11:00")
      expect(save(issued_on: "2026-10-12", start_time: "11:30")[:start_time]).to eq("11:30")
    end

    it "remembers the dates of details that came from a merged event" do
      save("fp-other", issued_on: "2026-10-26", start_time: nil, location: nil, deadline: "2026-11-06")
      notices.merge_into("fp-other", "fp-kept")
      expect(save(issued_on: "2026-10-19", deadline: "2026-11-02")[:deadline]).to eq("2026-11-06")
    end
  end

  # Both ways of joining two mentions: a newsletter that repeats an event, and a merge.
  {
    "a newsletter that repeats it" => ->(store, kept, other) { store.upsert(kept, other) },
    # A new event each time, because one that is already merged isn't merged again.
    "a merge" => lambda do |store, kept, other|
      id = "fp-#{SecureRandom.uuid}"
      store.upsert(id, other)
      store.merge_into(id, kept)
    end
  }.each do |description, join|
    describe "in #{description}" do
      define_method(:joined) do |first, second|
        notices.upsert("fp-kept", carnival.merge(first))
        join.call(notices, "fp-kept", carnival.merge(second))
      end

      it "takes the real last day over a single date" do
        one_day = { end_date: "2026-11-12" }
        expect(joined(one_day, { end_date: "2026-11-14" })[:end_date]).to eq("2026-11-14")
        expect(joined({}, one_day)[:end_date]).to eq("2026-11-14")
      end

      it "still asks for a review when an unsure mention gave some of the details" do
        sure = { needs_review: false }
        unsure = { needs_review: true, deadline: "2026-11-02" }
        expect(joined(sure, unsure.except(:deadline))[:needs_review]).to be(false)
        expect(joined(sure, unsure)[:needs_review]).to be(true)
        expect(joined(unsure, sure)[:needs_review]).to be(true)
      end

      it "takes the action text when the kept event only says that action is needed" do
        expect(joined({ action_required: true }, { action_required: "Return the note" })[:action_required])
          .to eq("Return the note")
      end

      it "takes the action text after a parent ticked Action needed, but not after they unticked it" do
        { true => "Return the note", false => false }.each do |ticked, expected|
          save("fp-kept", action_required: !ticked)
          notices.update_fields("fp-kept", carnival.merge(action_required: ticked))
          joined = join.call(notices, "fp-kept", carnival.merge(action_required: "Return the note"))
          expect(joined[:action_required]).to eq(expected)
        end
      end
    end
  end

  it "keeps following the newsletter's action text after a parent ticked Action needed" do
    save
    notices.update_fields("fp-kept", carnival.merge(action_required: true))
    save("fp-other", action_required: "Return the note and $25")
    notices.merge_into("fp-other", "fp-kept")

    expect(save(action_required: "Return the note and $30")[:action_required]).to eq("Return the note and $30")
  end

  it "stops asking for a review once a sure mention gives every detail" do
    save(needs_review: true, start_time: "07:15")
    expect(save(needs_review: false)).to include(start_time: "09:00", needs_review: false)
  end

  it "keeps asking for a review of an unsure last day until a sure mention repeats it" do
    save(needs_review: true, end_date: "2026-11-14")
    expect(save(needs_review: false)).to include(end_date: "2026-11-14", needs_review: true)
    expect(save(needs_review: false, end_date: "2026-11-12")[:needs_review]).to be(true)
    expect(save(needs_review: false, end_date: "2026-11-14")[:needs_review]).to be(false)
  end

  it "stops asking for a review of an unsure one-day event once a sure mention repeats it" do
    save(needs_review: true, end_date: "2026-11-12")
    expect(save(needs_review: false)[:needs_review]).to be(false)
  end

  describe "merging" do
    it "never ends before it starts" do
      save(start_time: nil, end_time: "10:00")
      save("fp-other", start_time: "11:00")
      expect(notices.merge_into("fp-other", "fp-kept")).to include(start_time: "11:00", end_time: nil)
    end

    it "calls an added event updated when a parent picks another title, date or place" do
      save
      save("fp-other", start_date: "2026-11-19")
      add_to_calendar
      unchanged = carnival.slice(:title, :start_date, :location)
      same = notices.merge_batch(["fp-other"], "fp-kept", field_overrides: unchanged)
      expect(same[:details_updated]).to be(false)

      save("fp-third")
      picked = notices.merge_batch(["fp-third"], "fp-kept", field_overrides: { start_date: "2026-11-19" })
      expect(picked).to include(start_date: "2026-11-19", details_updated: true)
      expect(notices.get("fp-kept")[:details_updated]).to be(true)
    end
  end
end
