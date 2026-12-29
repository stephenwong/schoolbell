# frozen_string_literal: true

require "date"
require "json"
require_relative "../../item_counts"
require_relative "../../routine_days"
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

    # Fictional newsletters (zero PII): mixed, skipped-routine, events-only and
    # failed rows. Printed before the sample events, so change the dates together.
    DEMO_NEWSLETTERS = [
      { sha256: "demo-n-1", status: "ok", newsletter_heading: "Newsletter 9th September, Term 3 Week 8",
        newsletter_heading_date: "2030-09-09", source_url: "https://school.example.edu.au/enews?nid=101",
        parsed_at: Time.utc(2030, 9, 10, 1), created_at: Time.utc(2030, 9, 9, 1) },
      { sha256: "demo-n-2", status: "ok", newsletter_heading: "Newsletter 16th September, Term 3 Week 9",
        newsletter_heading_date: "2030-09-16", source_url: "https://school.example.edu.au/enews?nid=102",
        parsed_at: Time.utc(2030, 9, 16, 1), created_at: Time.utc(2030, 9, 16, 1) },
      { sha256: "demo-n-3", status: "ok", newsletter_heading: "Newsletter 23rd September, Term 3 Week 10",
        newsletter_heading_date: "2030-09-23", source_url: "https://school.example.edu.au/enews?nid=103",
        parsed_at: Time.utc(2030, 9, 23, 1), created_at: Time.utc(2030, 9, 23, 1) },
      { sha256: "demo-n-4", status: "failed", newsletter_heading: "Newsletter 21st October, Term 4 Week 2",
        newsletter_heading_date: "2030-10-21", source_url: "https://school.example.edu.au/enews?nid=104",
        error_reason: "Timed out",
        parsed_at: Time.utc(2030, 10, 21, 1), created_at: Time.utc(2030, 10, 21, 1) },
      # Duplicate-week orphan (same heading/week as demo-n-1) with nothing linked to it,
      # so the table's Duplicate week badge + "Nothing found" row have a live example.
      { sha256: "demo-n-5", status: "ok", newsletter_heading: "Newsletter 9th September, Term 3 Week 8",
        newsletter_heading_date: "2030-09-09", source_url: "https://school.example.edu.au/enews?nid=105",
        parsed_at: Time.utc(2030, 9, 9, 0, 30), created_at: Time.utc(2030, 9, 9, 0, 30) },
      # Routines-only issue: its sole linked item is the Choir rehearsal routine.
      { sha256: "demo-n-6", status: "ok", newsletter_heading: "Newsletter 2nd September, Term 3 Week 7",
        newsletter_heading_date: "2030-09-02", source_url: "https://school.example.edu.au/enews?nid=106",
        parsed_at: Time.utc(2030, 9, 2, 1), created_at: Time.utc(2030, 9, 2, 1) }
    ].freeze

    SAMPLE_JSON_PATH = File.expand_path("../../../data/sample_extracted.json", __dir__)
    SAMPLE_YEAR_START = Date.new(2030, 1, 1)
    # The first day of the demo's sample week. Monday 14 October is pupil-free.
    DEMO_TODAY = Date.new(2030, 10, 15)

    ROUTINE_FIELDS_AS_PRINTED = [*RoutineDays::PATTERN_FIELDS, :confidence, :section_name, :source_quote,
                                 :newsletter_sha256].freeze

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
      status = demo_status(entry["status"], ItemCounts::EVENT_STATUSES)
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
        no_school: entry["no_school"],
        prep_notes: entry["prep_notes"], prep_idea: entry["prep_idea"], prep_idea_used: false,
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
        on: SAMPLE_YEAR_START
      ) || {}
      {
        id: "demo-r-#{idx + 1}", fingerprint: "demo-r-#{idx + 1}", title: entry["title"],
        year_groups: Array(entry["year_groups"]).freeze, days_of_week: Array(entry["days_of_week"]).freeze,
        effective_label: entry["effective_label"] || term_info[:effective_label],
        start_date: entry["start_date"] || term_info[:start_date],
        end_date: entry["end_date"] || term_info[:end_date],
        reminder_time: entry["reminder_time"] || ValidationConstants::DEFAULT_REMINDER_TIME,
        **ROUTINE_FIELDS_AS_PRINTED.to_h { |field| [field, entry[field.to_s]] },
        newsletter_sha256s: Array(entry["newsletter_sha256s"]).freeze,
        status: demo_status(entry["status"], ItemCounts::ROUTINE_STATUSES),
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
