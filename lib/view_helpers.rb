# frozen_string_literal: true

require "date"
require "uri"
require_relative "security/static_assets"
require_relative "term_calendar"
require_relative "year_groups"

module SchoolBell
  module ViewHelpers # rubocop:disable Metrics/ModuleLength
    WHOLE_SCHOOL_LABELS = YearGroups::WHOLE_SCHOOL_LABELS
    PRIMARY_YEAR_GROUPS = YearGroups::PRIMARY_YEAR_GROUPS
    KINDERGARTEN_ALIASES = YearGroups::KINDERGARTEN_ALIASES
    STATUS_LABELS = { "pending" => "To review", "approved" => "Added", "skipped" => "Skipped" }.freeze
    SYNC_STATUS_LABELS = { "synced" => "In Calendar", "demo_synced" => "Added (demo)",
                           "detached" => "Removed from Calendar" }.freeze
    NEWSLETTER_STATUS_LABELS = { "failed" => "Couldn't read" }.freeze
    EVENT_FOUND_SEGMENTS = [["pending", "to review"], ["approved", "added"], ["skipped", "skipped"]].freeze
    ROUTINE_FOUND_SEGMENTS = [["pending", "to review"], ["synced", "added"], ["skipped", "skipped"]].freeze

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
      record = symbolize_record_keys(notice)
      return "All day" if record[:all_day]

      s = format_clock_time(record[:start_time])
      e = format_clock_time(record[:end_time])
      return "#{s} – #{e}" if s && e

      s || e || "Time TBC"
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
      STATUS_LABELS.fetch(status.to_s, status.to_s.capitalize)
    end

    def friendly_sync_status(sync_status)
      SYNC_STATUS_LABELS[sync_status.to_s]
    end

    def friendly_newsletter_status(status)
      NEWSLETTER_STATUS_LABELS.fetch(status.to_s, status.to_s.capitalize)
    end

    def newsletter_issue_label(newsletter)
      heading = newsletter_value(newsletter, :newsletter_heading).to_s.strip
      return heading unless heading.empty?

      title = newsletter_value(newsletter, :newsletter_title).to_s.strip
      return title unless title.empty?

      sha = newsletter_value(newsletter, :sha256).to_s.strip
      sha.empty? ? "Newsletter" : "Newsletter (#{sha[0, 8]})"
    end

    def newsletter_week_key(newsletter)
      date = newsletter_effective_date(newsletter)
      return nil unless date

      key = week_group_for(date.iso8601)[:key]
      key == "tbd" ? nil : key
    end

    def sort_newsletters(newsletters)
      Array(newsletters).sort_by { |newsletter| newsletter_sort_key(newsletter) }
    end

    def duplicate_newsletter_weeks(newsletters)
      counts = Hash.new(0)
      Array(newsletters).each do |newsletter|
        next unless newsletter_value(newsletter, :status).to_s == "ok"

        key = newsletter_week_key(newsletter)
        counts[key] += 1 if key
      end
      counts.select { |_key, count| count > 1 }.keys
    end

    def group_newsletter_yield(notices, routines)
      yield_by_sha = {}
      Array(notices).each { |notice| add_notice_to_yield(yield_by_sha, notice) }
      Array(routines).each { |routine| add_routine_to_yield(yield_by_sha, routine) }
      # Notices with no newsletter link still group under nil; drop it so the
      # view only ever looks up real newsletter SHAs.
      yield_by_sha.delete(nil)
      yield_by_sha.delete("")
      yield_by_sha
    end

    def newsletter_found_lines(counts, events_path:, routines_path:)
      [
        newsletter_found_line(counts&.dig(:events), kind: :events, path: events_path),
        newsletter_found_line(counts&.dig(:routines), kind: :routines, path: routines_path)
      ].compact
    end

    def format_newsletter_timestamp(value)
      time = newsletter_time(value)
      return "" unless time

      time.strftime("%-d %b, %-I:%M%P")
    end

    def newsletter_scanned_date(newsletter)
      parsed = newsletter_time(newsletter_value(newsletter, :parsed_at))
      return "" unless parsed

      parsed.strftime("%-d %b")
    end

    def newsletter_scanned_tooltip(newsletter)
      parsed = newsletter_time(newsletter_value(newsletter, :parsed_at))
      return "" unless parsed

      base = format_newsletter_timestamp(newsletter_value(newsletter, :parsed_at))
      created = newsletter_time(newsletter_value(newsletter, :created_at))
      return base unless created && created.to_date < parsed.to_date

      "Rescanned #{base} · first scanned #{created.strftime("%-d %b")}"
    end

    def newsletter_source_url(url)
      text = url.to_s.strip
      return nil if text.empty? || text.match?(/["\s]/)

      uri = URI.parse(text)
      return nil unless uri.is_a?(URI::HTTPS)
      return nil if uri.host.to_s.empty?
      return nil unless uri.userinfo.to_s.empty?

      uri.to_s
    rescue URI::InvalidURIError, ArgumentError
      nil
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

    def event_icon_for(notice)
      record = symbolize_record_keys(notice)
      cat_icon = EVENT_CATEGORY_ICONS[record[:category].to_s]
      return asset_path(cat_icon) if cat_icon

      haystack = "#{record[:title]} #{record[:section_name]}"
      matched = EVENT_ICON_RULES.find { |pattern, _path| pattern.match?(haystack) }
      matched ? asset_path(matched[1]) : asset_path(DEFAULT_EVENT_ICON)
    end

    def date_tile_tone(notice)
      record = symbolize_record_keys(notice)
      return "coral" if notice_action_required?(record)
      return "marigold" if record[:needs_review]
      return "teal" if %w[approved synced].include?(record[:status])

      %w[teal marigold coral][record[:title].to_s.bytes.sum % 3]
    end

    def notice_action_required?(notice)
      value = symbolize_record_keys(notice)[:action_required]
      value ? !value.to_s.strip.empty? : false
    end

    def week_group_for(iso_date)
      TermCalendar.week_group_for(iso_date)
    end

    def term_group_for(routine, today: Date.today)
      TermCalendar.term_group_for(routine, today: today)
    end

    def sort_routines_by_term(routines, today: Date.today)
      Array(routines).sort_by do |routine|
        [term_group_for(routine, today: today)[:sort_key], routine[:title].to_s.downcase]
      end
    end

    def routine_card_data_attrs(routine, today: Date.today)
      record = symbolize_record_keys(routine)
      group = term_group_for(record, today: today)
      {
        "data-routine-status" => (record[:status] || "pending").to_s,
        "data-year-groups" => notice_year_group_attr(record),
        "data-term-key" => group[:key],
        "data-term-label" => group[:label],
        "data-term-range" => group[:date_range],
        "data-term-current" => group[:current].to_s,
        "data-term-sort-key" => group[:sort_key].join("|")
      }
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
      record = symbolize_record_keys(notice)
      week = week_group_for(record[:start_date])
      { "data-status" => record[:status].to_s, "data-start-date" => record[:start_date].to_s,
        "data-end-date" => record[:end_date].to_s,
        "data-start-time" => record[:start_time].to_s, "data-year-groups" => notice_year_group_attr(record),
        "data-action-required" => notice_action_required?(record).to_s,
        "data-needs-review" => (record[:needs_review] == true).to_s,
        "data-week-key" => week[:key], "data-week-label" => week[:label],
        "data-week-range" => week[:date_range] }
    end

    def sort_notices_by_date(notices)
      Array(notices).sort_by { |notice| notice_sort_key(notice) }
    end

    # Blank dates sort last; dated notices sort descending by raw ISO bytes,
    # then ascending by start_time and title.
    def notice_sort_key(notice)
      date = notice[:start_date].to_s.strip
      tail = [notice[:start_time].to_s.strip, notice[:title].to_s.downcase]
      return [1, [], *tail] if date.empty?

      [0, descending_date_key(date), *tail]
    end

    def descending_date_key(iso_date)
      iso_date.bytes.map(&:-@)
    end

    private

    # Normalize string/symbol keys once per public helper (#101) so helpers
    # agree on one key shape; values (including false/nil) pass through.
    def symbolize_record_keys(record)
      return record unless record.is_a?(Hash)

      record.transform_keys(&:to_sym)
    rescue NoMethodError, ArgumentError
      record
    end

    def parse_iso_date(iso_date)
      TermCalendar.parse_iso_date(iso_date)
    end

    def newsletter_value(newsletter, key)
      return nil unless newsletter.respond_to?(:[])

      newsletter[key] || newsletter[key.to_s]
    end

    # Heading-parsed date names the issue; the effective newsletter_date
    # (stored, else scanned local date) is only the fallback.
    def newsletter_effective_date(newsletter)
      parse_iso_date(newsletter_value(newsletter, :newsletter_heading_date)) ||
        parse_iso_date(newsletter_value(newsletter, :newsletter_date))
    end

    def newsletter_sort_key(newsletter)
      date = newsletter_effective_date(newsletter)
      parsed = newsletter_time(newsletter_value(newsletter, :parsed_at))
      [date ? 0 : 1, date ? -date.jd : 0, -(parsed ? parsed.to_i : 0)]
    end

    def empty_newsletter_yield
      {
        events: { total: 0, pending: 0, approved: 0, skipped: 0 },
        routines: { total: 0, pending: 0, synced: 0, skipped: 0 }
      }
    end

    def add_notice_to_yield(yield_by_sha, notice)
      record = symbolize_record_keys(notice)
      return if record[:status].to_s == "merged"

      entry = (yield_by_sha[record[:newsletter_sha256]] ||= empty_newsletter_yield)
      entry[:events][:total] += 1
      status = record[:status].to_s
      entry[:events][status.to_sym] += 1 if %w[pending approved skipped].include?(status)
    end

    def add_routine_to_yield(yield_by_sha, routine)
      record = symbolize_record_keys(routine)
      sha = record[:newsletter_sha256]
      return if sha.to_s.empty?

      entry = (yield_by_sha[sha] ||= empty_newsletter_yield)
      entry[:routines][:total] += 1
      status = record[:status].to_s
      status = "pending" if status.empty?
      entry[:routines][status.to_sym] += 1 if %w[pending synced skipped].include?(status)
    end

    def newsletter_found_line(bucket, kind:, path:)
      total = bucket&.dig(:total).to_i
      return nil unless bucket && total.positive?

      definitions = kind == :events ? EVENT_FOUND_SEGMENTS : ROUTINE_FOUND_SEGMENTS
      known = definitions.filter_map do |key, label|
        count = bucket[key.to_sym].to_i
        [key, label, count] if count.positive?
      end
      segments = known.map do |key, label, count|
        newsletter_found_segment([key, label, count], known_size: known.size, total: total, kind: kind, path: path)
      end
      singular, plural = kind == :events ? %w[event events] : %w[routine routines]
      word = total == 1 ? singular : plural
      { kind: kind, total: total, prefix: "#{total} #{word}",
        shorthand: segments.size == 1 && known.first[2] == total, segments: segments }
    end

    def newsletter_found_segment(segment, known_size:, total:, kind:, path:)
      key, label, count = segment
      shorthand = known_size == 1 && count == total
      text = if shorthand
               total == 1 ? label : "all #{label}"
             else
               "#{count} #{label}"
             end
      href = kind == :events ? "#{path}?tab=#{key}" : path
      { key: key, count: count, label: label, text: text, href: href }
    end

    def newsletter_time(value)
      return value.getlocal if value.respond_to?(:getlocal)
      return value.to_time.getlocal if value.respond_to?(:to_time)

      nil
    rescue StandardError
      nil
    end
  end # rubocop:enable Metrics/ModuleLength
end
