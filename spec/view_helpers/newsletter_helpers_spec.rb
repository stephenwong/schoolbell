# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/view_helpers"
require_relative "../support/view_helpers_context"

RSpec.describe SchoolBell::ViewHelpers do
  include_context "view helpers"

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
      expect(helper.newsletter_issue_label(Object.new)).to eq("Newsletter")
    end

    it "delegates newsletter tile data to the presenter (BL-030)" do
      row = { status: "ok", newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
              newsletter_heading_date: "2026-10-12" }

      expect(helper.newsletter_tile_data(row, nil))
        .to eq(SchoolBell::ViewHelpers::NewsletterPresenter.newsletter_tile_data(row, nil))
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

    it "groups yield by newsletter_sha256 into nested event/routine status buckets" do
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
        { newsletter_sha256: "sha1", status: "synced" },
        { newsletter_sha256: "sha1", status: "skipped" },
        { newsletter_sha256: "sha1", status: nil },
        { newsletter_sha256: "other", status: "approved" },
        { newsletter_sha256: nil, status: "pending" }
      ]

      yield_by_sha = helper.group_newsletter_yield(notices, routines)
      expect(yield_by_sha["sha1"]).to eq(
        events: { total: 4, pending: 2, approved: 1, skipped: 1, past: 0, other_years: 0 },
        routines: { total: 4, pending: 2, synced: 1, skipped: 1, other_years: 0 }
      )
      # Cross-newsletter merge credit: the merged record linked to "other" is
      # excluded; only current links count. An "approved" routine status is
      # unknown for routines, so it counts toward the total only.
      expect(yield_by_sha["other"]).to eq(
        events: { total: 1, pending: 1, approved: 0, skipped: 0, past: 0, other_years: 0 },
        routines: { total: 1, pending: 0, synced: 0, skipped: 0, other_years: 0 }
      )
    end

    it "builds Option A plain-text found lines for mixed counts" do
      mixed = {
        events: { total: 4, pending: 2, approved: 1, skipped: 1, past: 0, other_years: 0 },
        routines: { total: 2, pending: 1, synced: 1, skipped: 0, other_years: 0 }
      }
      lines = helper.newsletter_found_lines(mixed)

      expect(lines.map { |line| line[:prefix] }).to eq(["4 events", "2 routines"])
      expect(lines[0][:segments]).to eq([
                                          { key: "pending", count: 2, label: "to review", text: "2 to review" },
                                          { key: "approved", count: 1, label: "added", text: "1 added" },
                                          { key: "skipped", count: 1, label: "skipped", text: "1 skipped" }
                                        ])
      expect(lines[1][:segments]).to eq([
                                          { key: "pending", count: 1, label: "to review", text: "1 to review" },
                                          { key: "synced", count: 1, label: "added", text: "1 added" }
                                        ])
    end

    it "uses shorthand segments when a single status accounts for the whole total" do
      shorthand = {
        events: { total: 8, pending: 0, approved: 0, skipped: 8, past: 0, other_years: 0 },
        routines: { total: 1, pending: 0, synced: 1, skipped: 0, other_years: 0 }
      }
      shorthand_lines = helper.newsletter_found_lines(shorthand)
      expect(shorthand_lines[0][:prefix]).to eq("8 events")
      expect(shorthand_lines[0][:segments]).to eq([
                                                    { key: "skipped", count: 8, label: "skipped",
                                                      text: "all skipped" }
                                                  ])
      expect(shorthand_lines[1][:prefix]).to eq("1 routine")
      expect(shorthand_lines[1][:segments].map { |segment| segment[:text] }).to eq(["added"])
    end

    it "omits zero-total lines, renders unknown-status-only lines segmentless, and yields no lines when empty" do
      events_only = { events: { total: 1, pending: 0, approved: 1, skipped: 0, past: 0, other_years: 0 },
                      routines: { total: 0, pending: 0, synced: 0, skipped: 0, other_years: 0 } }
      events_only_lines = helper.newsletter_found_lines(events_only)
      expect(events_only_lines.map { |l| l[:prefix] }).to eq(["1 event"])

      unknown_only = { events: { total: 0, pending: 0, approved: 0, skipped: 0, past: 0, other_years: 0 },
                       routines: { total: 1, pending: 0, synced: 0, skipped: 0, other_years: 0 } }
      unknown_lines = helper.newsletter_found_lines(unknown_only)
      expect(unknown_lines.map { |l| [l[:prefix], l[:segments]] }).to eq([["1 routine", []]])

      empty = { events: { total: 0, pending: 0, approved: 0, skipped: 0, past: 0, other_years: 0 },
                routines: { total: 0, pending: 0, synced: 0, skipped: 0, other_years: 0 } }
      expect(helper.newsletter_found_lines(empty)).to eq([])
      expect(helper.newsletter_found_lines(nil)).to eq([])
    end

    it "counts event statuses outside the known buckets toward total only" do
      yield_by_sha = helper.group_newsletter_yield(
        [{ newsletter_sha256: "sha1", status: "synced" }],
        []
      )

      expect(yield_by_sha["sha1"]).to eq(
        events: { total: 1, pending: 0, approved: 0, skipped: 0, past: 0, other_years: 0 },
        routines: { total: 0, pending: 0, synced: 0, skipped: 0, other_years: 0 }
      )
    end

    it "formats a Date timestamp through its to_time as local midnight" do
      expect(helper.format_newsletter_timestamp(Date.new(2026, 10, 12))).to eq("12 Oct, 12:00am")
    end

    it "formats a compact scanned date and tooltip in local time and tolerates nil or string timestamps" do
      parsed = Time.utc(2026, 10, 11, 14, 0)
      nl = { parsed_at: parsed, created_at: Time.utc(2026, 10, 3, 14, 0) }

      expect(helper.format_newsletter_timestamp(parsed)).to eq("12 Oct, 1:00am")
      expect(helper.newsletter_scanned_date(nl)).to eq("12 Oct")
      expect(helper.newsletter_scanned_tooltip(nl)).to eq("Rescanned 12 Oct, 1:00am · first scanned 4 Oct")
      same_day = { parsed_at: parsed, created_at: Time.utc(2026, 10, 11, 13, 0) }
      expect(helper.newsletter_scanned_tooltip(same_day)).to eq("12 Oct, 1:00am")
      expect(helper.newsletter_scanned_date({ parsed_at: nil })).to eq("")
      expect(helper.newsletter_scanned_tooltip({ parsed_at: nil })).to eq("")
      expect(helper.newsletter_scanned_tooltip({ parsed_at: "2026-10-12" })).to eq("")
      expect(helper.format_newsletter_timestamp(nil)).to eq("")
    end

    it "returns the stripped URL only for valid HTTPS URLs with a host and no userinfo" do
      expect(helper.newsletter_source_url("https://school.example.edu.au/enews?nid=1"))
        .to eq("https://school.example.edu.au/enews?nid=1")
      expect(helper.newsletter_source_url("https://school.example.edu.au/enews"))
        .to eq("https://school.example.edu.au/enews")
      expect(helper.newsletter_source_url("  https://school.example.edu.au/enews?a=1&b=2  "))
        .to eq("https://school.example.edu.au/enews?a=1&b=2")
      expect(helper.newsletter_source_url("http://school.example.edu.au/enews?nid=1")).to be_nil
      expect(helper.newsletter_source_url("javascript://example.com/%0aalert(1)?nid=1")).to be_nil
      expect(helper.newsletter_source_url("//school.example.edu.au/enews?nid=1")).to be_nil
      expect(helper.newsletter_source_url("/relative/path?nid=1")).to be_nil
      expect(helper.newsletter_source_url("https:///path?nid=1")).to be_nil
      expect(helper.newsletter_source_url("https://user:pass@school.example.edu.au/enews")).to be_nil
      expect(helper.newsletter_source_url("https://school.example.edu.au/enews?nid=%zz")).to be_nil
      expect(helper.newsletter_source_url('https://school.example.edu.au/enews?x="y"')).to be_nil
      expect(helper.newsletter_source_url("not a url")).to be_nil
      expect(helper.newsletter_source_url("")).to be_nil
      expect(helper.newsletter_source_url(nil)).to be_nil
    end

    it "delegates BL-027 linking helpers to NewsletterLinkingPresenter" do
      newsletter = { sha256: "sha-a", newsletter_heading_date: "2026-10-12",
                     newsletter_heading: "Newsletter A" }
      expect(helper.newsletter_short_label(newsletter)).to eq("Term 4 Wk 1 · 12 Oct")

      record = { fingerprint: "fp-1", title: "Zoo", start_date: "2026-10-20", status: "pending",
                 year_groups: ["Year 3"], newsletter_sha256: "sha-a" }
      expect(helper.newsletter_item_href(record, kind: :events, today: Date.new(2026, 10, 1),
                                                 default_year_groups: ["Year 3"]))
        .to eq("/events?tab=pending#notice-fp-1")
      expect(helper.newsletter_item_status_badge(record, kind: :events, today: Date.new(2026, 10, 1)))
        .to eq({ label: "To review", css: "badge-review" })
      expect(helper.record_newsletter_links(record, { "sha-a" => newsletter }).first[:href])
        .to eq("/newsletters#nl-sha-a")

      grouped = helper.group_newsletter_items([record], [], today: Date.new(2026, 10, 1),
                                                            default_year_groups: ["Year 3"])
      expect(grouped["sha-a"][:events].size).to eq(1)
    end
  end
end
