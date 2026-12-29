# frozen_string_literal: true

require "spec_helper"
require_relative "../../support/fake_deps"

# A routine with no last day repeats in Google Calendar for ever, holidays
# included, so it should only be blank when nobody knows it.
RSpec.describe "Routine dates" do
  include_context "rack app with fake deps"

  let(:csrf_path) { "/routines" }
  let(:routine_id) { "a" * 64 }
  let(:event_id) { "b" * 64 }

  before do
    allow(Date).to receive(:today).and_return(Date.new(2026, 10, 1))
    sign_in_via_callback(mocks[:oauth])
  end

  def add_routine(fields)
    new_routine do
      post_with_csrf("/routines", { "title" => "Library Day", "days_of_week" => ["TU"] }.merge(fields), csrf: csrf)
    end
  end

  def new_routine
    earlier = deps[:repo].list_routines
    yield
    (deps[:repo].list_routines - earlier).first
  end

  def edit_routine(fields)
    routine = deps[:repo].get_routine(routine_id)
    form = routine.slice(:title, :effective_label, :start_date, :end_date).transform_keys(&:to_s)
    changed = { "days_of_week" => routine[:days_of_week], "changed" => fields.keys.join(",") }
    post_with_csrf("/routines/#{routine_id}/edit", form.merge(changed, fields), csrf: csrf, htmx: true)
    dates(deps[:repo].get_routine(routine_id))
  end

  def dates(routine)
    routine.values_at(:start_date, :end_date)
  end

  def save_term_three(**fields)
    seed_routine(routine_id, title: "Library Day", year_groups: ["Year 2"], days_of_week: ["TU"], status: "pending",
                             effective_label: "Term 3", start_date: "2026-07-20", end_date: "2026-09-25", **fields)
  end

  it "keeps the last day it had when only its first day changes" do
    save_term_three(start_date: "2026-08-03", end_date: "2026-09-04")
    expect(edit_routine("start_date" => "2026-08-10")).to eq(%w[2026-08-10 2026-09-04])
  end

  it "refuses an end date before the start date, instead of dropping it" do
    save_term_three
    message = "The end date must be on or after the start date"

    expect(edit_routine("start_date" => "2026-10-12")).to eq(%w[2026-07-20 2026-09-25])
    expect([last_response.status, last_response.body]).to eq([422, message])

    add_routine("title" => "Band", "start_date" => "2026-11-10", "end_date" => "2025-12-18")
    expect([last_response.status, last_response.body]).to eq([422, message])
    expect(deps[:repo].list_routines.map { |routine| routine[:title] }).to eq(["Library Day"])
  end

  it "uses the dates of the term in the label when none are typed" do
    expect(dates(add_routine("effective_label" => "Term 1 2027"))).to eq(%w[2027-02-03 2027-04-09])
    expect(dates(add_routine("effective_label" => "Term 4"))).to eq(%w[2026-10-12 2026-12-18])
    expect(dates(add_routine("effective_label" => "Term 3"))).to eq(%w[2027-07-20 2027-09-24])
  end

  it "uses only the weeks in the label when it names them" do
    expect(dates(add_routine("effective_label" => "Term 4 Weeks 5 to 10"))).to eq(%w[2026-11-09 2026-12-18])
    start_only = add_routine("effective_label" => "Term 4 Weeks 5 to 8", "start_date" => "2026-11-17")
    expect(dates(start_only)).to eq(%w[2026-11-17 2026-12-04])
    # Without an end it would repeat for ever.
    after_its_weeks = add_routine("effective_label" => "Term 4 Weeks 5 to 8", "start_date" => "2026-12-07")
    expect(dates(after_its_weeks)).to eq(%w[2026-12-07 2026-12-18])
  end

  it "takes only the missing date from the term when one is typed" do
    start_only = add_routine("effective_label" => "Term 4", "start_date" => "2026-11-03")
    expect(dates(start_only)).to eq(%w[2026-11-03 2026-12-18])
    end_only = add_routine("effective_label" => "Term 1 2027", "end_date" => "2027-03-23")
    expect(dates(end_only)).to eq(%w[2027-02-03 2027-03-23])

    save_term_three(end_date: nil)
    expect(edit_routine("start_date" => "2026-07-28")).to eq(%w[2026-07-28 2026-09-25])
  end

  it "fills in a saved routine's missing dates whatever else is changed" do
    save_term_three(effective_label: "Term 1 2027", start_date: "", end_date: nil)
    expect(edit_routine("title" => "Library")).to eq(%w[2027-02-03 2027-04-09])
  end

  it "fills in a saved routine's missing end when nothing is changed" do
    save_term_three(end_date: nil)
    expect(edit_routine({})).to eq(%w[2026-07-20 2026-09-25])
  end

  it "follows a later term after filling in an end that no parent typed, but keeps one they chose" do
    term_four = { title: "Library Day", year_groups: ["Year 2"], days_of_week: ["TU"], effective_label: "Term 4",
                  start_date: "2026-10-12", end_date: "2026-12-18" }
    allow(Time).to receive(:now).and_return(Time.utc(2026, 9, 1))
    after = { "title" => "Library", "effective_label" => "Term 3 choir",
              "end_date" => "2026-09-18" }.to_h do |field, typed|
      mocks[:store]["test_routines"]&.clear
      save_term_three(end_date: nil)
      edit_routine(field => typed)
      deps[:repo].upsert_routine(routine_id, term_four)
      [field, deps[:repo].get_routine(routine_id)[:end_date]]
    end

    expect(after).to eq("title" => "2026-12-18", "effective_label" => "2026-09-25", "end_date" => "2026-09-18")
  end

  it "doesn't count the other date as typed when a parent gives only one" do
    save_term_three(start_date: "", end_date: nil)
    edit_routine("start_date" => "2026-07-28", "end_date" => "", "changed" => "start_date")

    expect(deps[:repo].get_routine(routine_id)).to include(end_date: "2026-09-25", edited_fields: ["start_date"])
  end

  it "leaves out a first day that a parent cleared, after another scan" do
    save_term_three(effective_label: "Winter")
    edit_routine("start_date" => "", "changed" => "start_date,end_date", "end_date" => "")
    deps[:repo].upsert_routine(routine_id, { title: "Library Day", year_groups: ["Year 2"], days_of_week: ["TU"],
                                             start_date: "2026-07-20", end_date: "2026-09-25" })

    expect(dates(deps[:repo].get_routine(routine_id)).map(&:to_s)).to eq(["", ""])
  end

  it "never moves saved dates when the label isn't changed" do
    save_term_three(effective_label: "Term 4")
    expect(edit_routine("title" => "Library")).to eq(%w[2026-07-20 2026-09-25])
  end

  it "leaves the dates as typed when they don't suit the term, and blank for a label that isn't a term" do
    after_term = add_routine("effective_label" => "Term 3 2026", "start_date" => "2026-11-03")
    expect(dates(after_term)).to eq(["2026-11-03", nil])
    expect(dates(add_routine("effective_label" => "Winter"))).to eq(["", nil])
    expect(dates(add_routine({}))).to eq(["", nil])
  end

  it "moves the dates along when only the label changes to another term" do
    save_term_three

    expect(edit_routine("effective_label" => "Term 4")).to eq(%w[2026-10-12 2026-12-18])
    expect(edit_routine("effective_label" => "Term 4 choir")).to eq(%w[2026-10-12 2026-12-18])
  end

  it "moves a start in an earlier term along too, when the routine has no end" do
    save_term_three(end_date: nil)

    expect(edit_routine("effective_label" => "Term 4")).to eq(%w[2026-10-12 2026-12-18])
  end

  it "keeps a start that suits the new label, when the routine has no end" do
    save_term_three(end_date: nil)

    expect(edit_routine("effective_label" => "Terms 3 and 4")).to eq(%w[2026-07-20 2026-12-18])
  end

  it "keeps dates that already suit the new label, and those typed with it" do
    save_term_three(effective_label: nil, start_date: "2026-10-06", end_date: "2026-11-24")

    expect(edit_routine("effective_label" => "Term 4")).to eq(%w[2026-10-06 2026-11-24])
    expect(edit_routine("effective_label" => "Term 1", "start_date" => "2027-02-09", "end_date" => "2027-03-30"))
      .to eq(%w[2027-02-09 2027-03-30])
    expect(edit_routine("title" => "Library")).to eq(%w[2027-02-09 2027-03-30])
  end

  it "refuses a date in another century, instead of dropping it" do
    save_term_three

    expect(edit_routine("end_date" => "0027-09-25")).to eq(%w[2026-07-20 2026-09-25])
    expect([last_response.status, last_response.body]).to eq([422, "Enter dates between 2000 and 2099"])
  end

  it "applies the same rules on the demo" do
    path = "/demo/routines/demo-r-1/edit"
    form = { "title" => "Sports uniform", "days_of_week" => ["TU"], "start_date" => "2030-10-14" }

    post_with_csrf(path, form.merge("end_date" => "2030-10-01"), csrf: csrf, htmx: true)
    expect(last_response.status).to eq(422)
    post_with_csrf(path, form.merge("end_date" => "0030-12-01"), csrf: csrf, htmx: true)
    expect(last_response.status).to eq(422)

    post_with_csrf(path, form.merge("start_date" => "", "effective_label" => "Term 1 2027"), csrf: csrf, htmx: true)
    expect(last_response.body).to include("3 Feb 2027 – 9 Apr 2027")
  end

  describe "Convert to Routine" do
    def convert(**fields)
      seed_notice(event_id, title: "Swimming Lessons", year_groups: ["Year 2"], likely_routine: true, **fields)
      routine = new_routine { post_with_csrf("/notices/#{event_id}/convert_to_routine", csrf: csrf, htmx: true) }
      dates(routine) if routine
    end

    it "ends on the event's own last day when it runs for weeks" do
      expect(convert(start_date: "2026-10-16", end_date: "2026-11-27")).to eq(%w[2026-10-16 2026-11-27])
    end

    it "counts a week exactly as running for weeks" do
      expect(convert(start_date: "2026-10-16", end_date: "2026-10-23")).to eq(%w[2026-10-16 2026-10-23])
    end

    it "otherwise ends with the school term" do
      expect(convert(start_date: "2026-11-11")).to eq(%w[2026-11-11 2026-12-18])
    end

    it "ends with the term when the event lasts a day or two" do
      expect(convert(start_date: "2026-11-12", end_date: "2026-11-13")).to eq(%w[2026-11-12 2026-12-18])
    end

    it "has no end when the event is in the school holidays" do
      expect(convert(start_date: "2026-12-22")).to eq(["2026-12-22", nil])
    end

    it "keeps the end of a routine that is already saved" do
      library = { title: "Swimming Lessons", year_groups: ["Year 2"], days_of_week: ["FR"] }
      seed_routine(SchoolBell::Dedup::Deduper.routine_fingerprint(library),
                   **library, start_date: "2026-10-16", end_date: "2026-11-27", status: "pending")

      convert(start_date: "2026-10-23")
      expect(dates(deps[:repo].list_routines.first)).to eq(%w[2026-10-16 2026-11-27])
    end

    it "keeps the days of a saved routine that a newer newsletter moved" do
      library = { title: "Swimming Lessons", year_groups: ["Year 2"], days_of_week: ["FR"] }
      id = SchoolBell::Dedup::Deduper.routine_fingerprint(library)
      answers = [%w[TH], %w[TH FR]].map do |days|
        mocks[:store]["test_routines"]&.clear
        seed_routine(id, **library, days_of_week: days, start_date: "2026-10-16", end_date: "2026-11-27",
                                    status: "synced", sync_status: "synced", cal_event_id: "cal-1")
        convert(start_date: "2026-10-23", status: "pending")
        [last_response.status, *deps[:repo].get_routine(id).values_at(:days_of_week, :status)]
      end

      expect(answers).to eq([[422, %w[TH], "synced"], [200, %w[TH FR], "synced"]])
    end

    it "takes the event's day when the saved routine ended before it" do
      library = { title: "Swimming Lessons", year_groups: ["Year 2"], days_of_week: ["FR"] }
      id = SchoolBell::Dedup::Deduper.routine_fingerprint(library)
      seed_routine(id, **library, days_of_week: ["TH"], start_date: "2026-07-21", end_date: "2026-09-25",
                                  status: "pending")
      convert(start_date: "2026-10-23")

      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_routine(id)).to include(days_of_week: ["FR"], start_date: "2026-10-23")
    end

    it "changes nothing on a routine in the calendar when it refuses" do
      library = { title: "Swimming Lessons", year_groups: ["Year 2"], days_of_week: ["FR"] }
      id = SchoolBell::Dedup::Deduper.routine_fingerprint(library)
      seed_routine(id, **library, start_date: "2026-10-23", end_date: nil, status: "synced", sync_status: "synced",
                                  cal_event_id: "cal-1")
      before = deps[:repo].get_routine(id)
      convert(start_date: "2026-10-16", newsletter_sha256: "c" * 64)

      expect(last_response.status).to eq(422)
      expect(deps[:repo].get_routine(id)).to eq(before)
    end

    it "keeps the event when the saved routine is on the other week, or its week isn't known" do
      library = { title: "Swimming Lessons", year_groups: ["Year 2"], days_of_week: ["FR"] }
      id = SchoolBell::Dedup::Deduper.routine_fingerprint(library)
      answers = [{ repeats: "fortnightly", fortnight_from: "2026-10-12" }, { repeats: "fortnightly" },
                 { repeats: "monthly", month_week: 3 }, { repeats: "monthly", month_week: 4 }].map do |pattern|
        mocks[:store]["test_routines"]&.clear
        seed_routine(id, **library, start_date: "2026-10-12", end_date: "2026-12-18", **pattern)
        convert(start_date: "2026-10-23", status: "pending")
        last_response.status
      end

      expect(answers).to eq([422, 422, 422, 200])
    end

    it "keeps the event when the saved routine leaves out its date" do
      library = { title: "Swimming Lessons", year_groups: ["Year 2"], days_of_week: ["FR"] }
      id = SchoolBell::Dedup::Deduper.routine_fingerprint(library)
      seed_routine(id, **library, start_date: "2026-10-23", end_date: "2026-12-18", status: "pending")

      convert(start_date: "2026-10-16")
      expect([last_response.status, last_response.body]).to match([422, /doesn't include this date/])
      expect(deps[:repo].get_notice(event_id)[:status]).to eq("pending")
      expect(deps[:repo].get_routine(id)).to include(days_of_week: ["FR"], newsletter_sha256s: [])

      deps[:repo].update_routine_fields(id, { start_date: "2026-10-16", days_of_week: ["TH"] })
      convert(start_date: "2026-10-16")
      expect(last_response.status).to eq(422)

      deps[:repo].update_routine_fields(id, { days_of_week: %w[TH FR] })
      convert(start_date: "2026-10-16")
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice(event_id)[:status]).to eq("skipped")
    end
  end

  it "shows the last day of a routine that has no first day" do
    save_term_three(start_date: nil, end_date: "2027-04-09")

    get "/routines"
    expect(last_response.body).to include("Until 9 Apr 2027")
  end

  it "says how to get a term's dates and how long a routine is kept" do
    get "/routines"
    expect(last_response.body).to include("Leave a date blank to use the term above.")
    expect(last_response.body).to include("A routine you don't add to your calendar is kept at least 180 " \
                                          "days after it ends, or after the last change if it has no end.")
  end
end
