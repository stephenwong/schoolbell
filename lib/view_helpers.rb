# frozen_string_literal: true

require "date"
require_relative "security/static_assets"
require_relative "term_calendar"

module SchoolBell
  module ViewHelpers # rubocop:disable Metrics/ModuleLength
    WHOLE_SCHOOL_LABELS = ["k-6", "k–6", "all", "whole school", "all years"].freeze
    PRIMARY_YEAR_GROUPS = ["Kindergarten", "Year 1", "Year 2", "Year 3", "Year 4", "Year 5", "Year 6"].freeze
    KINDERGARTEN_ALIASES = %w[k kindy kindergarten].freeze
    STATUS_LABELS = { "pending" => "To review", "approved" => "Added", "skipped" => "Skipped" }.freeze
    SYNC_STATUS_LABELS = { "synced" => "In Calendar", "demo_synced" => "Added (demo)",
                           "detached" => "Removed from Calendar" }.freeze
    NEWSLETTER_STATUS_LABELS = { "ok" => "Ready", "failed" => "Couldn't read" }.freeze

    EVENT_CATEGORY_ICONS = {
      "sport" => "/images/icons/sport.svg",
      "excursion" => "/images/icons/excursion.svg",
      "book" => "/images/icons/book.svg",
      "holiday" => "/images/icons/holiday.svg",
      "canteen" => "/images/icons/canteen.svg",
      "celebration" => "/images/icons/celebration.svg",
      "community" => "/images/icons/community.svg",
      "general" => "/images/icons/general.svg"
    }.freeze
    EVENT_ICON_RULES = [
      [/sport|athletic|swim|cross\s+country|gala|carnival|soccer|netball|rugby|cricket/i, "/images/icons/sport.svg"],
      [/excursion|zoo|camp|museum|bus|field\s+trip|incursion/i, "/images/icons/excursion.svg"],
      [/book|library|report|reading|literacy|numeracy|curriculum|stem|science/i, "/images/icons/book.svg"],
      [/pupil\s+free|development\s+day|holiday|vacation|oosh|last\s+day|first\s+day/i, "/images/icons/holiday.svg"],
      [/canteen|lunch|bbq|sausage|pizza|bakery|breakfast|food|coffee/i, "/images/icons/canteen.svg"],
      [/assembly|award|graduation|concert|carol|mass|liturgy|nativity|parade|christmas|easter|presentation/i,
       "/images/icons/celebration.svg"],
      [/p&c|p&f|parent|meeting|wellbeing|community|mufti|fundrais|volunteer|harmony|uniform|mercy/i,
       "/images/icons/community.svg"]
    ].freeze
    DEFAULT_EVENT_ICON = "/images/icons/general.svg"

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

    def format_time_range(notice)
      return "All day" if notice[:all_day]

      s = format_clock_time(notice[:start_time])
      e = format_clock_time(notice[:end_time])
      return "#{s} – #{e}" if s && e

      s || "Time TBC"
    end

    def format_clock_time(hhmm)
      return nil if hhmm.to_s.strip.empty?

      parts = hhmm.to_s.strip.split(":")
      return hhmm.to_s if parts.size < 2

      hour = parts[0].to_i
      display_hour = (hour % 12).zero? ? 12 : hour % 12
      format("%<h>d:%<m>02d %<s>s", h: display_hour, m: parts[1].to_i, s: hour >= 12 ? "PM" : "AM")
    end

    def friendly_status(status)
      STATUS_LABELS.fetch(status.to_s, status.to_s.capitalize)
    end

    def friendly_sync_status(sync_status)
      SYNC_STATUS_LABELS[sync_status.to_s]
    end

    def friendly_newsletter_status(status)
      NEWSLETTER_STATUS_LABELS.fetch(status.to_s, status.to_s.capitalize)
    end

    def collect_year_groups(notices)
      extras = Array(notices).flat_map { |n| Array(n[:year_groups]) }.map { |g| normalize_year_group(g) }
                             .reject { |g| g.empty? || whole_school_label?(g) || PRIMARY_YEAR_GROUPS.include?(g) }
                             .uniq.sort
      PRIMARY_YEAR_GROUPS + extras
    end

    def normalize_year_group(label)
      cleaned = label.to_s.strip
      return "Kindergarten" if KINDERGARTEN_ALIASES.include?(cleaned.downcase)

      cleaned
    end

    def whole_school_label?(label)
      WHOLE_SCHOOL_LABELS.include?(label.to_s.strip.downcase)
    end

    def notice_year_group_attr(notice)
      groups = Array(notice[:year_groups]).map { |g| normalize_year_group(g) }.reject(&:empty?)
      return "all" if groups.empty? || groups.any? { |g| whole_school_label?(g) }

      groups.uniq.join("|")
    end

    def nav_current_attr(path_prefix)
      request.path.start_with?(path_prefix) ? 'aria-current="page"' : ""
    end

    def event_icon_for(notice)
      cat_icon = EVENT_CATEGORY_ICONS[notice[:category].to_s]
      return cat_icon if cat_icon

      haystack = "#{notice[:title]} #{notice[:section_name]}"
      matched = EVENT_ICON_RULES.find { |pattern, _path| pattern.match?(haystack) }
      matched ? matched[1] : DEFAULT_EVENT_ICON
    end

    def date_tile_tone(notice)
      return "coral" if notice_action_required?(notice)
      return "marigold" if notice[:needs_review]
      return "teal" if %w[approved synced].include?(notice[:status])

      %w[teal marigold coral][notice[:title].to_s.bytes.sum % 3]
    end

    def notice_action_required?(notice)
      ![nil, false].include?(notice[:action_required]) && !notice[:action_required].to_s.strip.empty?
    end

    def week_group_for(iso_date)
      TermCalendar.week_group_for(iso_date)
    end

    def notice_past?(notice, today: Date.today)
      end_str = notice[:end_date].to_s.strip
      start_str = notice[:start_date].to_s.strip
      effective = end_str.empty? ? start_str : end_str
      return false if effective.empty?

      date = parse_iso_date(effective)
      return false unless date

      date < today
    end

    def notice_tab_counts(notices, today: Date.today)
      counts = { upcoming: 0, pending: 0, approved: 0, skipped: 0, past: 0 }
      Array(notices).each do |n|
        if notice_past?(n, today: today)
          counts[:past] += 1
        else
          status = n[:status].to_s
          counts[:upcoming] += 1 unless status == "skipped"
          counts[status.to_sym] += 1 if counts.key?(status.to_sym)
        end
      end
      counts
    end

    def notice_card_data_attrs(notice)
      week = week_group_for(notice[:start_date])
      { "data-status" => notice[:status].to_s, "data-start-date" => notice[:start_date].to_s,
        "data-end-date" => notice[:end_date].to_s,
        "data-start-time" => notice[:start_time].to_s, "data-year-groups" => notice_year_group_attr(notice),
        "data-action-required" => notice_action_required?(notice).to_s,
        "data-needs-review" => (notice[:needs_review] == true).to_s,
        "data-week-key" => week[:key], "data-week-label" => week[:label],
        "data-week-range" => week[:date_range] }
    end

    def sort_notices_by_date(notices)
      Array(notices).sort_by do |n|
        d = n[:start_date].to_s.strip
        if d.empty?
          [1, [], n[:start_time].to_s.strip, n[:title].to_s.downcase]
        else
          [0, d.bytes.map(&:-@), n[:start_time].to_s.strip, n[:title].to_s.downcase]
        end
      end
    end

    private

    def parse_iso_date(iso_date)
      Date.iso8601(iso_date.to_s.strip)
    rescue Date::Error
      nil
    end
  end # rubocop:enable Metrics/ModuleLength
end
