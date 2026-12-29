# frozen_string_literal: true

require "date"
require_relative "security/static_assets"
require_relative "term_calendar"
require_relative "view_helpers/newsletter_helpers"
require_relative "view_helpers/notice_routine_helpers"
require_relative "view_helpers/week_helpers"
require_relative "year_groups"

module SchoolBell
  module ViewHelpers
    include NewsletterHelpers
    include NoticeRoutineHelpers
    include WeekHelpers

    STATUS_LABELS = { "pending" => "To review", "approved" => "Added", "skipped" => "Skipped" }.freeze
    SYNC_STATUS_LABELS = { "synced" => "In Calendar", "updated" => "In Calendar",
                           "demo_synced" => "Added (demo)", "detached" => "Removed from Calendar" }.freeze
    NEWSLETTER_STATUS_LABELS = { "failed" => "Couldn't read" }.freeze
    def asset_path(path)
      Security::StaticAssets.versioned_path(path)
    end

    def format_date_parts(iso_date)
      date = parse_iso_date(iso_date)
      return { month: "TBD", day: "—", weekday: "", year: nil } unless date

      { month: date.strftime("%b").upcase, day: date.strftime("%-d"), weekday: date.strftime("%a"), year: date.year }
    end

    def format_short_date(iso_date, today: Date.today)
      date = parse_iso_date(iso_date)
      return iso_date.to_s unless date

      date.year == today.year ? date.strftime("%-d %b") : date.strftime("%-d %b %Y")
    end

    # With its weekday, such as "Mon 18 Oct".
    def format_day(date, today: Date.today)
      "#{date.strftime("%a")} #{format_short_date(date.iso8601, today: today)}"
    end

    def format_time_range(notice)
      record = symbolize_record_keys(notice)
      return "All day" if record[:all_day]

      s = format_clock_time(record[:start_time])
      e = format_clock_time(record[:end_time])
      return "#{s} – #{e}" if s && e

      s || (e && "Until #{e}") || "Time TBC"
    end

    def format_clock_time(hhmm)
      text = hhmm.to_s.strip
      return nil if text.empty?
      # Colon-free values (e.g. "noon") pass through untouched; colon values
      # must be a strict 24-hour clock time or they render as nothing (#95).
      return text unless text.include?(":")

      match = /\A(\d{1,2}):([0-5]\d)\z/.match(text)
      return nil unless match

      hour = match[1].to_i
      return nil if hour > 23

      display_hour = (hour % 12).zero? ? 12 : hour % 12
      format("%<h>d:%<m>02d %<s>s", h: display_hour, m: match[2].to_i, s: hour >= 12 ? "PM" : "AM")
    end

    def friendly_status(status)
      label_or_capitalized(STATUS_LABELS, status)
    end

    def friendly_sync_status(sync_status)
      SYNC_STATUS_LABELS[sync_status.to_s]
    end

    def friendly_newsletter_status(status)
      label_or_capitalized(NEWSLETTER_STATUS_LABELS, status)
    end

    def collect_year_groups(notices)
      YearGroups.collect_year_groups(notices)
    end

    def normalize_year_group(label)
      YearGroups.normalize_year_group(label)
    end

    def whole_school_label?(label)
      YearGroups.whole_school_label?(label)
    end

    def notice_year_group_attr(notice)
      YearGroups.notice_year_group_attr(notice)
    end

    def matching_children_for(record, children)
      YearGroups.matching_children(children, symbolize_record_keys(record)[:year_groups])
    end

    def nav_current_attr(path_prefix)
      request.path.start_with?(path_prefix) ? 'aria-current="page"' : ""
    end

    # BL-028: distinct document title per section. Longest segment wins, so
    # /demo/routines is Routines rather than Events (bare start_with? on
    # "/demo" would also match it).
    def page_title
      segments = request.path.split("/").reject(&:empty?)
      return "This week · SchoolBell" if segments.include?("week")
      return "Routines · SchoolBell" if segments.include?("routines")
      return "Newsletters · SchoolBell" if segments.include?("newsletters")
      return "Settings · SchoolBell" if segments.include?("settings")
      return "Events · SchoolBell" if segments.empty?
      return "Events · SchoolBell" if segments.include?("events") || segments.include?("demo")

      "SchoolBell"
    end

    def week_group_for(iso_date)
      TermCalendar.week_group_for(iso_date)
    end

    def term_group_for(routine, today: Date.today)
      TermCalendar.term_group_for(routine, today: today)
    end

    private

    # Normalize string/symbol keys once per public helper (#101) so helpers
    # agree on one key shape; values (including false/nil) pass through.
    def symbolize_record_keys(record)
      YearGroups.symbolize_keys(record)
    end

    def label_or_capitalized(labels, status)
      labels.fetch(status.to_s, status.to_s.capitalize)
    end

    def parse_iso_date(iso_date)
      TermCalendar.parse_iso_date(iso_date)
    end
  end
end
