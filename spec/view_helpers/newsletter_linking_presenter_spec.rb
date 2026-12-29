# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/view_helpers"

RSpec.describe SchoolBell::ViewHelpers::NewsletterLinkingPresenter do
  let(:today) { Date.new(2026, 10, 1) }

  def newsletter(**attrs)
    { sha256: attrs[:sha], newsletter_heading_date: attrs[:heading_date], newsletter_date: attrs[:date],
      newsletter_heading: attrs[:heading], newsletter_title: attrs[:title] }
  end

  def notice(**attrs)
    start_date = attrs.fetch(:start_date, "2026-10-20")
    {
      fingerprint: attrs[:fp], title: attrs.fetch(:title, "Zoo"), start_date: start_date,
      end_date: attrs.fetch(:end_date, start_date), start_time: attrs[:start_time],
      status: attrs.fetch(:status, "pending"), sync_status: attrs.fetch(:sync_status, "unsynced"),
      year_groups: attrs.fetch(:year_groups, ["Year 3"]),
      newsletter_sha256: attrs.fetch(:sha, "sha-a"), newsletter_sha256s: attrs[:shas]
    }.merge(attrs.except(:fp, :sha, :shas, :start_time, :title, :status, :year_groups, :sync_status))
  end

  def routine(**attrs)
    {
      fingerprint: attrs[:fp], title: attrs.fetch(:title, "Library"),
      days_of_week: attrs.fetch(:days, %w[TU FR]), start_date: attrs[:start_date],
      status: attrs.fetch(:status, "pending"), sync_status: attrs.fetch(:sync_status, "unsynced"),
      year_groups: attrs.fetch(:year_groups, ["Year 3"]),
      newsletter_sha256: attrs.fetch(:sha, "sha-a"), newsletter_sha256s: attrs[:shas]
    }.merge(attrs.except(:fp, :sha, :shas, :days, :title, :status, :year_groups, :sync_status, :start_date))
  end

  describe ".newsletter_short_label" do
    it "formats term dates as Term N Wk M · D Mon" do
      nl = newsletter(sha: "s1", heading_date: "2026-10-12")
      expect(described_class.newsletter_short_label(nl)).to eq("Term 4 Wk 1 · 12 Oct")
    end

    it "falls back to D Mon YYYY for holiday and unmapped-year dates" do
      expect(described_class.newsletter_short_label(newsletter(sha: "s2", date: "2026-10-05")))
        .to eq("5 Oct 2026")
      expect(described_class.newsletter_short_label(newsletter(sha: "s3", date: "2035-05-01")))
        .to eq("1 May 2035")
    end

    it "falls back to the truncated issue label for undated newsletters" do
      long = newsletter(sha: "s4", heading: "A" * 40)
      expect(described_class.newsletter_short_label(long)).to eq("#{"A" * 32}…")

      short = newsletter(sha: "s5", title: "Term 4 Week 9")
      expect(described_class.newsletter_short_label(short)).to eq("Term 4 Week 9")
    end

    it "prefers the heading date over newsletter_date and survives invalid dates" do
      nl = newsletter(sha: "s6", heading_date: "2026-10-12", date: "2026-01-05")
      expect(described_class.newsletter_short_label(nl)).to eq("Term 4 Wk 1 · 12 Oct")

      bogus = newsletter(sha: "s7", date: "not-a-date", title: "Bogus Issue")
      expect(described_class.newsletter_short_label(bogus)).to eq("Bogus Issue")
    end
  end

  describe ".group_newsletter_items" do
    def group(notices, routines, selected: ["Year 3"])
      described_class.group_newsletter_items(notices, routines, today: today,
                                                                default_year_groups: selected, demo_mode: false)
    end

    it "places items under every SHA in newsletter_sha256s, marking secondary buckets" do
      item = notice(fp: "fp-1", shas: %w[sha-a sha-b])
      grouped = group([item], [])

      expect(grouped.keys).to contain_exactly("sha-a", "sha-b")
      expect(grouped["sha-a"][:events].size).to eq(1)
      expect(grouped["sha-a"][:events].first[:secondary]).to be(false)
      expect(grouped["sha-b"][:events].first[:secondary]).to be(true)
    end

    it "falls back to the primary SHA when newsletter_sha256s is absent, excludes merged and blank SHAs" do
      merged = notice(fp: "fp-m", status: "merged")
      blank = notice(fp: "fp-blank", sha: nil, shas: [])
      grouped = group([notice(fp: "fp-1"), merged, blank], [])

      expect(grouped.keys).to eq(["sha-a"])
      expect(grouped["sha-a"][:events].map { |e| e[:fingerprint] }).to eq(["fp-1"])
    end

    it "sorts events ascending by date, then time, then title, with undated last by title" do
      items = [
        notice(fp: "fp-undated", start_date: nil, title: "Zebra"),
        notice(fp: "fp-later", start_date: "2026-10-21", title: "Alpha"),
        notice(fp: "fp-early", start_date: "2026-10-20", start_time: "09:00", title: "Beta"),
        notice(fp: "fp-none", start_date: "2026-10-20", title: "Charlie")
      ]
      expect(group(items, [])["sha-a"][:events].map { |e| e[:fingerprint] })
        .to eq(%w[fp-none fp-early fp-later fp-undated])
    end

    it "sorts undated timed events by title only, ignoring start_time (code review Round 1)" do
      items = [
        notice(fp: "u-z", start_date: nil, start_time: "08:00", title: "Zebra"),
        notice(fp: "u-a", start_date: nil, start_time: "15:00", title: "Alpha"),
        notice(fp: "u-m", start_date: nil, title: "Mike")
      ]

      expect(group(items, [])["sha-a"][:events].map { |e| e[:fingerprint] }).to eq(%w[u-a u-m u-z])
    end

    it "sorts routines ascending by start_date with undated last and formats weekday summaries" do
      items = [
        routine(fp: "r-undated", title: "Zumba"),
        routine(fp: "r-later", title: "Yoga", start_date: "2026-10-21", days: ["MO"]),
        routine(fp: "r-first", title: "Zither", start_date: "2026-10-14"),
        routine(fp: "r-weekly", title: "Library", days: %w[TU FR]),
        routine(fp: "r-fortnightly", title: "Mandarin", days: ["MO"], start_date: "2026-10-26", repeats: "fortnightly"),
        routine(fp: "r-monthly", title: "Newsclub", days: ["FR"], repeats: "monthly", month_week: -1)
      ]
      routines = group([], items)["sha-a"][:routines]

      expect(routines.map { |r| r[:fingerprint] }).to eq(%w[r-first r-later r-fortnightly r-weekly r-monthly r-undated])
      expect(routines.find { |r| r[:fingerprint] == "r-weekly" }[:date_label]).to eq("Every Tue, Fri")
      expect(routines.find { |r| r[:fingerprint] == "r-later" }[:date_label]).to eq("Mon · from 21 Oct")
      expect(%w[r-fortnightly r-monthly].map { |id| routines.find { |r| r[:fingerprint] == id }[:date_label] })
        .to eq(["Every second Mon · from 26 Oct", "Last Fri of the month"])
    end

    it "marks other_years only when a non-empty selection excludes the item (empty selection never tags)" do
      outside = notice(fp: "fp-out", year_groups: ["Year 5"])
      expect(group([outside], [], selected: ["Year 3"])["sha-a"][:events].first[:other_years]).to be(true)
      expect(group([outside], [], selected: [])["sha-a"][:events].first[:other_years]).to be(false)
      expect(group([notice(fp: "fp-in")], [])["sha-a"][:events].first[:other_years]).to be(false)
    end
  end

  describe ".newsletter_item_href" do
    def href(record, kind:, selected: ["Year 3"], demo: false)
      described_class.newsletter_item_href(record, kind: kind, today: today,
                                                   default_year_groups: selected, demo_mode: demo)
    end

    it "links events to their exact status tab, past winning over status" do
      expect(href(notice(fp: "fp-1"), kind: :events)).to eq("/events?tab=pending#notice-fp-1")
      expect(href(notice(fp: "fp-1", status: "approved"), kind: :events)).to eq("/events?tab=approved#notice-fp-1")
      expect(href(notice(fp: "fp-1", status: "skipped"), kind: :events)).to eq("/events?tab=skipped#notice-fp-1")
      expect(href(notice(fp: "fp-1", start_date: "2026-09-01"), kind: :events)).to eq("/events?tab=past#notice-fp-1")
      expect(href(notice(fp: "fp-1", status: "skipped", start_date: "2026-09-01"), kind: :events))
        .to eq("/events?tab=past#notice-fp-1")
    end

    it "appends &all=1 for other-year items" do
      expect(href(notice(fp: "fp-1", year_groups: ["Year 5"]), kind: :events))
        .to eq("/events?tab=pending&all=1#notice-fp-1")
    end

    it "links routines to pending/synced/skipped tabs with &all=1 for other years" do
      expect(href(routine(fp: "r-1", status: "synced"), kind: :routines)).to eq("/routines?tab=synced#routine-r-1")
      expect(href(routine(fp: "r-1", status: "skipped"), kind: :routines)).to eq("/routines?tab=skipped#routine-r-1")
      expect(href(routine(fp: "r-1", year_groups: ["Year 5"]), kind: :routines))
        .to eq("/routines?tab=pending&all=1#routine-r-1")
    end

    it "uses demo bases and demo ids in demo mode" do
      demo_event = { id: "demo-1", title: "Zoo", start_date: "2026-10-20", status: "pending",
                     year_groups: ["Year 3"], newsletter_sha256: "demo-n-1" }
      expect(href(demo_event, kind: :events, demo: true)).to eq("/demo?tab=pending#notice-demo-1")

      demo_routine = { id: "demo-r-9", title: "Library", days_of_week: ["TU"], status: "pending",
                       year_groups: ["Year 3"], newsletter_sha256: "demo-n-1" }
      expect(href(demo_routine, kind: :routines, demo: true)).to eq("/demo/routines?tab=pending#routine-demo-r-9")
    end
  end

  describe ".newsletter_item_status_badge" do
    def badge(record, kind:)
      described_class.newsletter_item_status_badge(record, kind: kind, today: today)
    end

    it "badges past events before status" do
      past = { start_date: "2026-09-01", end_date: "2026-09-01" }
      expect(badge(notice(fp: "f", status: "approved", **past), kind: :events))
        .to eq({ label: "Past · Added", css: "badge-neutral" })
      expect(badge(notice(fp: "f", status: "skipped", **past), kind: :events))
        .to eq({ label: "Past · Skipped", css: "badge-neutral" })
      expect(badge(notice(fp: "f", **past), kind: :events)).to eq({ label: "Past", css: "badge-neutral" })
    end

    it "badges future events by status and detached state" do
      expect(badge(notice(fp: "f", status: "approved", sync_status: "detached"), kind: :events))
        .to eq({ label: "Removed from Calendar", css: "badge-review" })
      expect(badge(notice(fp: "f", status: "approved"), kind: :events))
        .to eq({ label: "Added", css: "badge-added" })
      expect(badge(notice(fp: "f", status: "skipped"), kind: :events))
        .to eq({ label: "Skipped", css: "badge-neutral" })
      expect(badge(notice(fp: "f"), kind: :events)).to eq({ label: "To review", css: "badge-review" })
    end

    it "badges routines by status and detached state" do
      expect(badge(routine(fp: "r", status: "synced", sync_status: "detached"), kind: :routines))
        .to eq({ label: "Removed from Calendar", css: "badge-review" })
      expect(badge(routine(fp: "r", status: "synced"), kind: :routines))
        .to eq({ label: "Added", css: "badge-added" })
      expect(badge(routine(fp: "r", status: "skipped"), kind: :routines))
        .to eq({ label: "Skipped", css: "badge-neutral" })
      expect(badge(routine(fp: "r"), kind: :routines)).to eq({ label: "To review", css: "badge-review" })
    end
  end

  describe ".record_newsletter_links" do
    let(:by_sha) do
      {
        "sha-a" => newsletter(sha: "sha-a", heading_date: "2026-10-12", heading: "Newsletter A"),
        "sha-b" => newsletter(sha: "sha-b", date: "2026-10-19", heading: "Newsletter B")
      }
    end

    it "returns one primary link for a single resolved SHA" do
      links = described_class.record_newsletter_links(notice(fp: "f"), by_sha)
      expect(links).to eq([{ sha256: "sha-a", short_label: "Term 4 Wk 1 · 12 Oct", full_label: "Newsletter A",
                             href: "/newsletters#nl-sha-a", primary: true }])
    end

    it "orders the primary first with secondary links after it, and uses demo hrefs in demo mode" do
      record = notice(fp: "f", shas: %w[sha-a sha-b])
      links = described_class.record_newsletter_links(record, by_sha, demo_mode: true)

      expect(links.map { |l| l[:sha256] }).to eq(%w[sha-a sha-b])
      expect(links.map { |l| l[:primary] }).to eq([true, false])
      expect(links.last[:href]).to eq("/demo/newsletters#nl-sha-b")
      expect(links.last[:full_label]).to eq("Newsletter B")
    end

    it "derives links for legacy mention-only records in dual-read order" do
      record = { fingerprint: "f", newsletter_sha256: "sha-a",
                 mentions: [{ quote: "q", newsletter_sha256: "sha-b" }] }
      links = described_class.record_newsletter_links(record, by_sha)

      expect(links.map { |l| l[:sha256] }).to eq(%w[sha-a sha-b])
      expect(links.map { |l| l[:primary] }).to eq([true, false])
    end

    it "skips unknown SHAs and returns [] for blank or manual records" do
      expect(described_class.record_newsletter_links(notice(fp: "f", sha: "sha-gone"), by_sha)).to eq([])
      expect(described_class.record_newsletter_links(routine(fp: "r", sha: nil, shas: []), by_sha)).to eq([])
      expect(described_class.record_newsletter_links({}, by_sha)).to eq([])
    end

    it "marks only the record's primary SHA as primary even when it is unresolved" do
      record = notice(fp: "f", sha: "sha-gone", shas: %w[sha-gone sha-b])
      links = described_class.record_newsletter_links(record, by_sha)

      expect(links.map { |l| l[:primary] }).to eq([false])
    end
  end
end
