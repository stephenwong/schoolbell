# frozen_string_literal: true

require "spec_helper"
require_relative "../lib/view_helpers"

RSpec.describe SchoolBell::ViewHelpers do
  subject(:helper) do
    Class.new do
      include SchoolBell::ViewHelpers

      attr_accessor :request
    end.new
  end

  around do |example|
    original_tz = ENV.fetch("TZ", nil)
    ENV["TZ"] = "Australia/Sydney"
    example.run
  ensure
    original_tz ? ENV["TZ"] = original_tz : ENV.delete("TZ")
  end

  describe "#format_date_parts and #format_short_date" do
    it "formats valid ISO dates and falls back cleanly on blank or invalid dates" do
      expect(helper.format_date_parts("2026-09-18")).to eq(month: "SEP", day: "18", weekday: "Fri", year: 2026)
      expect(helper.format_date_parts(nil)).to eq(month: "TBD", day: "—", weekday: "", year: nil)
      expect(helper.format_date_parts("not-a-date")).to eq(month: "TBD", day: "—", weekday: "", year: nil)

      expect(helper.format_short_date("2026-09-16", today: Date.new(2026, 1, 1))).to eq("16 Sep")
      expect(helper.format_short_date("2025-12-15", today: Date.new(2026, 1, 1))).to eq("15 Dec 2025")
      expect(helper.format_short_date("bad")).to eq("bad")
    end
  end

  describe "#format_time_range and #format_clock_time" do
    it "formats all-day, range, single time, midnight, and missing times" do
      expect(helper.format_time_range(all_day: true)).to eq("All day")
      expect(helper.format_time_range(all_day: false, start_time: "08:30", end_time: "15:00"))
        .to eq("8:30 AM – 3:00 PM")
      expect(helper.format_time_range(all_day: false, start_time: "00:15")).to eq("12:15 AM")
      expect(helper.format_time_range(all_day: false, start_time: "12:00")).to eq("12:00 PM")
      expect(helper.format_time_range(all_day: false)).to eq("Time TBC")
      expect(helper.format_clock_time("noon")).to eq("noon")
    end
  end

  describe "#friendly_status, #friendly_sync_status, #friendly_newsletter_status" do
    it "maps known statuses and falls back gracefully" do
      expect(helper.friendly_status("pending")).to eq("To review")
      expect(helper.friendly_status("custom")).to eq("Custom")
      expect(helper.friendly_sync_status("synced")).to eq("In Calendar")
      expect(helper.friendly_sync_status("unsynced")).to be_nil
      expect(helper.friendly_newsletter_status("ok")).to eq("Ok")
      expect(helper.friendly_newsletter_status("failed")).to eq("Couldn't read")
    end
  end

  describe "#collect_year_groups and #notice_year_group_attr" do
    it "always includes Kindergarten and Year 1 to Year 6 plus any extra specific year groups" do
      notices = [
        { year_groups: ["Year 4", "Year 3", "K-6", "Year 7"] },
        { year_groups: [] },
        { year_groups: ["Year 3"] }
      ]
      expect(helper.collect_year_groups(notices)).to eq(
        ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6", "Year 7"]
      )
      expect(helper.notice_year_group_attr(year_groups: [])).to eq("all")
      expect(helper.notice_year_group_attr(year_groups: ["K-6"])).to eq("all")
      expect(helper.notice_year_group_attr(year_groups: ["Year 3", "Year 4"])).to eq("Year 3|Year 4")
    end
  end

  describe "#event_icon_for" do
    it "picks matching Risograph icons for school event categories and falls back cleanly" do
      expect(helper.event_icon_for(title: "Zone Athletics Carnival", section_name: "Sport"))
        .to eq("/images/icons/sport.svg")
      expect(helper.event_icon_for(title: "Stage 2 Zoo Excursion")).to eq("/images/icons/excursion.svg")
      expect(helper.event_icon_for(title: "Book Fair Afternoon")).to eq("/images/icons/book.svg")
      expect(helper.event_icon_for(title: "Pupil Free Day")).to eq("/images/icons/holiday.svg")
      expect(helper.event_icon_for(title: "Canteen Pizza Day")).to eq("/images/icons/canteen.svg")
      expect(helper.event_icon_for(title: "Christmas Carols & Awards")).to eq("/images/icons/celebration.svg")
      expect(helper.event_icon_for(title: "P&C Meeting", section_name: "Community"))
        .to eq("/images/icons/community.svg")
      expect(helper.event_icon_for(title: "General Reminder")).to eq("/images/icons/general.svg")
    end

    it "prefers allowlisted category icon and falls back to keyword rules for unknown categories" do
      expect(helper.event_icon_for({ title: "Walkathon", category: "sport" })).to eq("/images/icons/sport.svg")
      expect(helper.event_icon_for({ title: "Walkathon", category: "../evil" })).to eq("/images/icons/general.svg")
      expect(helper.event_icon_for({ title: "Swimming Carnival", category: nil })).to eq("/images/icons/sport.svg")
    end
  end

  describe "#date_tile_tone" do
    it "assigns coral for action_required, marigold for needs_review, teal for approved, and cycles otherwise" do
      expect(helper.date_tile_tone(title: "Excursion", action_required: true)).to eq("coral")
      expect(helper.date_tile_tone(title: "Book Fair", needs_review: true)).to eq("marigold")
      expect(helper.date_tile_tone(title: "Carnival", status: "approved")).to eq("teal")
      expect(%w[teal marigold coral]).to include(helper.date_tile_tone(title: "Assembly"))
    end
  end

  describe "#notice_action_required?" do
    it "treats truthy nonblank values as required and nil/false/blank as not required" do
      expect(helper.notice_action_required?(action_required: true)).to be(true)
      expect(helper.notice_action_required?(action_required: "Return slip")).to be(true)
      expect(helper.notice_action_required?(action_required: "  ")).to be(false)
      expect(helper.notice_action_required?(action_required: false)).to be(false)
      expect(helper.notice_action_required?(action_required: nil)).to be(false)
    end
  end

  describe "#sort_notices_by_date" do
    it "sorts notices latest-first by start_date, then start_time and title, placing missing dates last" do
      notices = [
        { title: "Step-Up", start_date: "2026-12-14", start_time: nil },
        { title: "Mass", start_date: "2026-12-10", start_time: "09:30" },
        { title: "TBD Event", start_date: nil, start_time: nil },
        { title: "Assembly", start_date: "2026-12-14", start_time: "09:00" },
        { title: "Craft", start_date: "2026-12-09", start_time: nil }
      ]

      sorted = helper.sort_notices_by_date(notices)
      expect(sorted.map { |n| n[:title] }).to eq(["Step-Up", "Assembly", "Mass", "Craft", "TBD Event"])
    end
  end

  describe "#notice_card_data_attrs" do
    it "returns shared data attributes for active and skipped notice cards" do
      notice = {
        status: "pending",
        start_date: "2026-09-18",
        start_time: "09:00",
        year_groups: ["Year 3", "Year 4"],
        action_required: "Sign permission note",
        needs_review: true
      }

      expect(helper.notice_card_data_attrs(notice)).to eq(
        "data-status" => "pending",
        "data-start-date" => "2026-09-18",
        "data-end-date" => "",
        "data-start-time" => "09:00",
        "data-year-groups" => "Year 3|Year 4",
        "data-action-required" => "true",
        "data-needs-review" => "true",
        "data-week-key" => "2026-09-14",
        "data-week-label" => "Term 3 · Week 9",
        "data-week-range" => "14–20 Sep 2026"
      )
    end

    it "includes data-end-date when provided" do
      expect(helper.notice_card_data_attrs(status: "pending", start_date: "2026-09-18", end_date: "2026-09-20"))
        .to include("data-start-date" => "2026-09-18", "data-end-date" => "2026-09-20")
    end

    it "normalizes missing optional fields" do
      expect(helper.notice_card_data_attrs(status: "skipped", start_date: nil, start_time: nil)).to eq(
        "data-status" => "skipped",
        "data-start-date" => "",
        "data-end-date" => "",
        "data-start-time" => "",
        "data-year-groups" => "all",
        "data-action-required" => "false",
        "data-needs-review" => "false",
        "data-week-key" => "tbd",
        "data-week-label" => "Date TBC",
        "data-week-range" => ""
      )
    end
  end

  describe "#notice_past?" do
    let(:today) { Date.new(2026, 9, 15) }

    it "returns false when both end_date and start_date are blank" do
      expect(helper.notice_past?({ start_date: nil, end_date: nil }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "", end_date: "  " }, today: today)).to be(false)
    end

    it "compares end_date (falling back to start_date) against today" do
      expect(helper.notice_past?({ start_date: "2026-09-14" }, today: today)).to be(true)
      expect(helper.notice_past?({ start_date: "2026-09-15" }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "2026-09-16" }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "2026-09-10", end_date: "2026-09-15" }, today: today)).to be(false)
      expect(helper.notice_past?({ start_date: "2026-09-10", end_date: "2026-09-14" }, today: today)).to be(true)
    end
  end

  describe "#week_group_for" do
    it "delegates to the NSW term calendar" do
      expect(helper.week_group_for("2026-01-28")[:label]).to eq("School Holidays")
      expect(helper.week_group_for("2026-10-19")[:label]).to eq("Term 4 · Week 2")
    end
  end

  describe "#sort_routines_by_term" do
    it "sorts chronologically by term group, then title, placing undated/custom/no-term last" do
      routines = [
        { title: "Zulu", effective_label: "Term 4", start_date: "2026-10-12", end_date: "2026-12-18" },
        { title: "Last", start_date: "2026-07-06", end_date: "2026-07-10" },
        { title: "Mid", effective_label: "Term 2" },
        { title: "Alpha", effective_label: "Term 1 2026" },
        { title: "Beta", effective_label: "Weekly swimming" },
        { title: "Next", effective_label: "Term 1 2027" }
      ]

      expect(helper.sort_routines_by_term(routines).map { |r| r[:title] })
        .to eq(%w[Alpha Zulu Next Mid Beta Last])
    end

    it "breaks ties within a term group by title" do
      routines = [
        { title: "Band", effective_label: "Term 2 2026" },
        { title: "Art", effective_label: "Term 2 2026" }
      ]

      expect(helper.sort_routines_by_term(routines).map { |r| r[:title] }).to eq(%w[Art Band])
    end
  end

  describe "#routine_card_data_attrs" do
    it "exposes the term group for divider rebuilding" do
      routine = { status: "pending", effective_label: "Term 4",
                  start_date: "2026-10-12", end_date: "2026-12-18" }

      expect(helper.routine_card_data_attrs(routine, today: Date.new(2026, 11, 2))).to eq(
        "data-routine-status" => "pending",
        "data-term-key" => "term-2026-4",
        "data-term-label" => "Term 4 · 2026",
        "data-term-range" => "12 Oct – 18 Dec 2026",
        "data-term-current" => "true",
        "data-term-sort-key" => "0|2026-10-12|4"
      )
    end

    it "normalizes routines with no term information" do
      attrs = helper.routine_card_data_attrs({}, today: Date.new(2026, 11, 2))

      expect(attrs).to include(
        "data-routine-status" => "pending",
        "data-term-key" => "no-term",
        "data-term-label" => "No term set",
        "data-term-current" => "false",
        "data-term-sort-key" => "3||0"
      )
    end
  end

  describe "newsletter table helpers" do
    it "labels issues by captured heading, falling back to the stored title then the SHA placeholder" do
      heading_row = { newsletter_heading: "Newsletter 24th November, Term 4 Week 7",
                      newsletter_title: "Gemini Title", newsletter_date: "2026-10-12" }
      expect(helper.newsletter_issue_label(heading_row)).to eq("Newsletter 24th November, Term 4 Week 7")
      expect(helper.newsletter_issue_label(newsletter_heading: "  Padded Heading  ")).to eq("Padded Heading")
      expect(helper.newsletter_issue_label(newsletter_title: "Term 4 Week 9")).to eq("Term 4 Week 9")
      expect(helper.newsletter_issue_label(newsletter_heading: " ", newsletter_title: "Stored Title"))
        .to eq("Stored Title")
      expect(helper.newsletter_issue_label(sha256: "abcdef1234567890")).to eq("Newsletter (abcdef12)")
      expect(helper.newsletter_issue_label(newsletter_date: "2026-10-12")).to eq("Newsletter")
      expect(helper.newsletter_issue_label({})).to eq("Newsletter")
    end

    it "keys weeks by Monday of the heading date first, then the effective date, nil for dateless rows" do
      expect(helper.newsletter_week_key(newsletter_date: "2026-10-14")).to eq("2026-10-12")
      expect(helper.newsletter_week_key(newsletter_date: "2026-01-28")).to eq("2026-01-26")
      expect(helper.newsletter_week_key(newsletter_heading_date: "2026-10-14",
                                        newsletter_date: "2026-01-28")).to eq("2026-10-12")
      expect(helper.newsletter_week_key(newsletter_heading_date: "bogus",
                                        newsletter_date: "2026-10-14")).to eq("2026-10-12")
      expect(helper.newsletter_week_key(newsletter_date: nil)).to be_nil
      expect(helper.newsletter_week_key({})).to be_nil
    end

    it "sorts by heading date over newsletter_date when the two disagree" do
      rows = [
        { sha256: "gemini-newer", newsletter_heading_date: "2026-10-05", newsletter_date: "2026-10-19",
          parsed_at: Time.utc(2026, 10, 19, 1) },
        { sha256: "heading-newer", newsletter_heading_date: "2026-10-19", newsletter_date: "2026-10-05",
          parsed_at: Time.utc(2026, 10, 5, 1) }
      ]

      expect(helper.sort_newsletters(rows).map { |n| n[:sha256] }).to eq(%w[heading-newer gemini-newer])
    end

    it "flags duplicate weeks by heading date even when newsletter_dates differ" do
      rows = [
        { sha256: "a", status: "ok", newsletter_heading_date: "2026-10-12", newsletter_date: "2026-01-05" },
        { sha256: "b", status: "ok", newsletter_heading_date: "2026-10-14", newsletter_date: "2026-02-02" }
      ]

      expect(helper.duplicate_newsletter_weeks(rows)).to eq(["2026-10-12"])
    end

    it "sorts newsletters newest-first by effective date then parsed_at, nils last without raising" do
      rows = [
        { sha256: "nodate", newsletter_date: nil, parsed_at: nil },
        { sha256: "older", newsletter_date: "2026-10-05", parsed_at: Time.utc(2026, 10, 5, 1) },
        { sha256: "newer-scan", newsletter_date: "2026-10-12", parsed_at: Time.utc(2026, 10, 13, 1) },
        { sha256: "newer", newsletter_date: "2026-10-12", parsed_at: Time.utc(2026, 10, 12, 1) },
        { sha256: "nodate2", newsletter_date: "bogus", parsed_at: Time.utc(2026, 12, 1, 1) }
      ]

      expect(helper.sort_newsletters(rows).map { |n| n[:sha256] })
        .to eq(%w[newer-scan newer older nodate2 nodate])
    end

    it "flags duplicate weeks only among dated ok rows sharing a Monday" do
      rows = [
        { sha256: "a", status: "ok", newsletter_date: "2026-10-12" },
        { sha256: "b", status: "ok", newsletter_date: "2026-10-14" },
        { sha256: "c", status: "ok", newsletter_date: "2026-10-19" },
        { sha256: "d", status: "failed", newsletter_date: "2026-10-13" },
        { sha256: "e", status: "ok", newsletter_date: nil },
        { sha256: "f", status: "ok", newsletter_date: nil }
      ]

      expect(helper.duplicate_newsletter_weeks(rows)).to eq(["2026-10-12"])
    end

    it "keys holiday duplicates by Monday date, not the shared School Holidays label" do
      same_monday = [
        { sha256: "h1", status: "ok", newsletter_date: "2026-01-27" },
        { sha256: "h2", status: "ok", newsletter_date: "2026-01-28" }
      ]
      different_mondays = [
        { sha256: "h1", status: "ok", newsletter_date: "2026-01-27" },
        { sha256: "h3", status: "ok", newsletter_date: "2026-02-03" }
      ]

      expect(helper.duplicate_newsletter_weeks(same_monday)).to eq(["2026-01-26"])
      expect(helper.duplicate_newsletter_weeks(different_mondays)).to eq([])
    end

    it "groups yield by newsletter_sha256 with an events status split" do
      notices = [
        { newsletter_sha256: "sha1", status: "pending" },
        { newsletter_sha256: "sha1", status: "pending" },
        { newsletter_sha256: "sha1", status: "approved" },
        { newsletter_sha256: "sha1", status: "skipped" },
        { newsletter_sha256: "sha1", status: "merged" },
        { newsletter_sha256: "other", status: "pending" },
        { newsletter_sha256: "other", status: "merged" }
      ]
      routines = [
        { newsletter_sha256: "sha1", status: "pending" },
        { newsletter_sha256: "sha1", status: "approved" },
        { newsletter_sha256: nil, status: "pending" }
      ]

      yield_by_sha = helper.group_newsletter_yield(notices, routines)
      expect(yield_by_sha["sha1"]).to eq(events: 4, routines: 2, pending: 2, approved: 1, skipped: 1)
      # Cross-newsletter merge credit: the merged record linked to "other" is
      # excluded; only current links count.
      expect(yield_by_sha["other"]).to eq(events: 1, routines: 0, pending: 1, approved: 0, skipped: 0)
      expect(helper.newsletter_yield_summary(yield_by_sha["sha1"])).to eq("4 events · 2 routines")
      expect(helper.newsletter_status_split(yield_by_sha["sha1"])).to eq("2 to review · 1 added · 1 skipped")
      expect(helper.newsletter_yield_summary({ events: 1, routines: 1 })).to eq("1 event · 1 routine")
      expect(helper.newsletter_yield_summary(nil)).to eq("0 events · 0 routines")
      expect(helper.newsletter_status_split(nil)).to eq("")
      expect(helper.newsletter_status_split({ pending: 0, approved: 0, skipped: 0 })).to eq("")
    end

    it "formats scanned and first-scanned lines in local time and tolerates nil or string timestamps" do
      parsed = Time.utc(2026, 10, 11, 14, 0)
      nl = { parsed_at: parsed, created_at: Time.utc(2026, 10, 3, 14, 0) }

      expect(helper.format_newsletter_timestamp(parsed)).to eq("12 Oct, 1:00am")
      expect(helper.newsletter_scanned_line(nl)).to eq("12 Oct, 1:00am")
      expect(helper.newsletter_first_scanned_line(nl)).to eq("first scanned 4 Oct")
      same_day = { parsed_at: parsed, created_at: Time.utc(2026, 10, 11, 13, 0) }
      expect(helper.newsletter_first_scanned_line(same_day)).to eq("")
      expect(helper.newsletter_scanned_line({ parsed_at: nil })).to eq("")
      expect(helper.newsletter_scanned_line({ parsed_at: "2026-10-12" })).to eq("")
      expect(helper.format_newsletter_timestamp(nil)).to eq("")
    end

    it "extracts a digits-only nid and returns nil for blank, malformed, hostless, or nid-less URLs" do
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid=1")).to eq("1")
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid=12345&x=1")).to eq("12345")
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid=%31%32")).to eq("12")
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid=abc&nid=123")).to be_nil
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?xnid=123")).to be_nil
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid2=123")).to be_nil
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid=")).to be_nil
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid=12a")).to be_nil
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews")).to be_nil
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews#nid=123")).to be_nil
      expect(helper.newsletter_source_nid("https://school.example.edu.au/enews?nid=%zz")).to be_nil
      expect(helper.newsletter_source_nid("")).to be_nil
      expect(helper.newsletter_source_nid(nil)).to be_nil
      expect(helper.newsletter_source_nid("not a url")).to be_nil
      expect(helper.newsletter_source_nid("/relative/path?nid=1")).to be_nil
      expect(helper.newsletter_source_nid("http://school.example.edu.au/enews?nid=1")).to be_nil
      expect(helper.newsletter_source_nid("javascript://example.com/%0aalert(1)?nid=1")).to be_nil
      expect(helper.newsletter_source_nid("//school.example.edu.au/enews?nid=1")).to be_nil
      expect(helper.newsletter_source_nid("https:///path?nid=1")).to be_nil
    end
  end

  describe "#notice_tab_counts" do
    let(:today) { Date.new(2026, 9, 15) }

    it "buckets upcoming notices by status and counts all past notices together" do
      notices = [
        { status: "pending", start_date: "2026-09-20" },
        { status: "approved", start_date: "2026-09-15" },
        { status: "skipped", start_date: "2026-09-22" },
        { status: "pending", start_date: nil },
        { status: "pending", start_date: "2026-09-10" },
        { status: "skipped", start_date: "2026-09-01" },
        { status: "approved", start_date: "2026-09-05", end_date: "2026-09-16" }
      ]

      expect(helper.notice_tab_counts(notices, today: today)).to eq(
        upcoming: 4,
        pending: 2,
        approved: 2,
        skipped: 1,
        past: 2
      )
    end
  end
end
