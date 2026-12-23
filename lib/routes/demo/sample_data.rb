# frozen_string_literal: true

require "json"
require_relative "../../term_calendar"
require_relative "../../validation_constants"

module SchoolBell
  # Fictional sample records behind the public /demo pages.
  module DemoSampleData
    # Hardcoded sample children so demo cards showcase "For <name>" badges.
    DEMO_CHILDREN = [
      { name: "Mia", year_group: "Year 3" }.freeze,
      { name: "Jack", year_group: "Year 5" }.freeze
    ].freeze

    # Fictional demo newsletters (zero PII) showcasing mixed/skipped-routine/events-only/failed rows.
    DEMO_NEWSLETTERS = [
      { sha256: "demo-n-1", status: "ok", newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
        newsletter_heading_date: "2026-10-12", source_url: "https://school.example.edu.au/enews?nid=101",
        parsed_at: Time.utc(2026, 10, 12, 1), created_at: Time.utc(2026, 10, 5, 1) },
      { sha256: "demo-n-2", status: "ok", newsletter_heading: "Newsletter 19th October, Term 4 Week 2",
        newsletter_heading_date: "2026-10-19", source_url: "https://school.example.edu.au/enews?nid=102",
        parsed_at: Time.utc(2026, 10, 19, 1), created_at: Time.utc(2026, 10, 19, 1) },
      { sha256: "demo-n-3", status: "ok", newsletter_heading: "Newsletter 26th October, Term 4 Week 3",
        newsletter_heading_date: "2026-10-26", source_url: "https://school.example.edu.au/enews?nid=103",
        parsed_at: Time.utc(2026, 10, 26, 1), created_at: Time.utc(2026, 10, 26, 1) },
      { sha256: "demo-n-4", status: "failed", newsletter_heading: "Newsletter 2nd November, Term 4 Week 4",
        newsletter_heading_date: "2026-11-02", source_url: "https://school.example.edu.au/enews?nid=104",
        error_reason: "Timed out",
        parsed_at: Time.utc(2026, 11, 2, 1), created_at: Time.utc(2026, 11, 2, 1) },
      # Duplicate-week orphan (same heading/week as demo-n-1) with nothing linked to it,
      # so the table's Duplicate week badge + "Nothing found" row have a live example.
      { sha256: "demo-n-5", status: "ok", newsletter_heading: "Newsletter 12th October, Term 4 Week 1",
        newsletter_heading_date: "2026-10-12", source_url: "https://school.example.edu.au/enews?nid=105",
        parsed_at: Time.utc(2026, 10, 12, 0, 30), created_at: Time.utc(2026, 10, 12, 0, 30) },
      # Routines-only issue: its sole linked item is the Choir rehearsal routine.
      { sha256: "demo-n-6", status: "ok", newsletter_heading: "Newsletter 28th September, Term 3 Week 10",
        newsletter_heading_date: "2026-09-28", source_url: "https://school.example.edu.au/enews?nid=106",
        parsed_at: Time.utc(2026, 9, 28, 1), created_at: Time.utc(2026, 9, 28, 1) }
    ].freeze

    SAMPLE_JSON_PATH = File.expand_path("../../../data/sample_extracted.json", __dir__)

    def self.sample_json
      @sample_json ||= JSON.parse(File.read(SAMPLE_JSON_PATH)).freeze
    end

    def self.demo_events_template
      @demo_events_template ||= begin
        raw = sample_json
        Array(raw["events"]).each_with_index.map { |ev, idx| build_demo_event(ev, idx) }.freeze
      end
    end

    def self.build_demo_event(entry, idx)
      status = demo_status(entry["status"], %w[pending approved skipped])
      {
        id: "demo-#{idx + 1}", title: entry["title"], start_date: entry["start_date"], end_date: entry["end_date"],
        start_time: entry["start_time"], end_time: entry["end_time"], all_day: entry["all_day"] == true,
        year_groups: Array(entry["year_groups"]).freeze, location: entry["location"],
        action_required: entry["action_required"] == true, deadline: entry["deadline"],
        confidence: entry["confidence"].to_f,
        needs_review: entry["confidence"].to_f < ValidationConstants::REVIEW_THRESHOLD,
        source_quote: entry["source_quote"], section_name: entry["section_name"],
        newsletter_sha256: entry["newsletter_sha256"],
        newsletter_sha256s: Array(entry["newsletter_sha256s"]).freeze, status: status,
        sync_status: status == "approved" ? "demo_synced" : "unsynced"
      }.freeze
    end

    def self.demo_status(value, allowed)
      allowed.include?(value) ? value : "pending"
    end

    def self.demo_routines_template
      @demo_routines_template ||= begin
        raw = sample_json
        Array(raw["routines"]).each_with_index.map do |entry, idx|
          build_demo_routine(entry, idx, raw["newsletter_title"])
        end.freeze
      end
    end

    # Pinned to the year of the sample events, so the demo routines and events
    # go out of date together (docs/runbooks/production-settings.md, upkeep).
    def self.build_demo_routine(entry, idx, newsletter_title)
      term_info = TermCalendar.resolve_term_dates(
        effective_label: entry["effective_label"], newsletter_title: newsletter_title,
        fallback_year: 2030
      ) || {}
      {
        id: "demo-r-#{idx + 1}", fingerprint: "demo-r-#{idx + 1}", title: entry["title"],
        year_groups: Array(entry["year_groups"]).freeze, days_of_week: Array(entry["days_of_week"]).freeze,
        effective_label: entry["effective_label"] || term_info[:effective_label],
        start_date: entry["start_date"] || term_info[:start_date],
        end_date: entry["end_date"] || term_info[:end_date],
        reminder_time: entry["reminder_time"] || ValidationConstants::DEFAULT_REMINDER_TIME,
        confidence: entry["confidence"],
        section_name: entry["section_name"],
        source_quote: entry["source_quote"], newsletter_sha256: entry["newsletter_sha256"],
        newsletter_sha256s: Array(entry["newsletter_sha256s"]).freeze,
        status: demo_status(entry["status"], %w[pending synced skipped]),
        sync_status: entry["status"] == "synced" ? "demo_synced" : "unsynced"
      }.freeze
    end

    private

    def demo_newsletters_by_sha
      DEMO_NEWSLETTERS.to_h { |nl| [nl[:sha256], nl] }
    end

    def load_demo_events
      DemoSampleData.demo_events_template.map { |ev| ev.merge(year_groups: ev[:year_groups].dup) }
    end

    def load_demo_routines
      DemoSampleData.demo_routines_template.map do |routine|
        routine.merge(year_groups: routine[:year_groups].dup, days_of_week: routine[:days_of_week].dup)
      end
    end
  end
end
