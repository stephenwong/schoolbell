# frozen_string_literal: true

require "date"
require "uri"
require_relative "../item_counts"
require_relative "../term_calendar"
require_relative "../year_groups"

module SchoolBell
  module ViewHelpers
    module NewsletterPresenter # rubocop:disable Metrics/ModuleLength
      EVENT_FOUND_SEGMENTS = [
        ["pending", "to review"], ["approved", "added"], ["skipped", "skipped"], ["past", "past"]
      ].freeze
      ROUTINE_FOUND_SEGMENTS = [["pending", "to review"], ["synced", "added"], ["skipped", "skipped"]].freeze

      module_function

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

        key = TermCalendar.week_group_for(date.iso8601)[:key]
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

      def group_newsletter_yield(notices, routines, today: Date.today, default_year_groups: [])
        ItemCounts.newsletter_yield(notices, routines, today: today, default_year_groups: default_year_groups)
      end

      def newsletter_found_lines(counts)
        [
          newsletter_found_line(counts&.dig(:events), kind: :events),
          newsletter_found_line(counts&.dig(:routines), kind: :routines)
        ].compact
      end

      def format_newsletter_timestamp(value)
        time = newsletter_time(value)
        return "" unless time

        time.strftime("%-d %b, %-I:%M%P")
      end

      def newsletter_scanned_date(newsletter)
        parsed = newsletter_parsed_time(newsletter)
        return "" unless parsed

        parsed.strftime("%-d %b")
      end

      def newsletter_scanned_tooltip(newsletter)
        parsed = newsletter_parsed_time(newsletter)
        return "" unless parsed

        base = format_newsletter_timestamp(parsed)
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

      def newsletter_value(newsletter, key)
        TermCalendar.value_for(newsletter, key)
      end

      # Heading-parsed date names the issue; the effective newsletter_date
      # (stored, else scanned local date) is only the fallback.
      def newsletter_effective_date(newsletter)
        TermCalendar.parse_iso_date(newsletter_value(newsletter, :newsletter_heading_date)) ||
          TermCalendar.parse_iso_date(newsletter_value(newsletter, :newsletter_date))
      end

      def newsletter_sort_key(newsletter)
        date = newsletter_effective_date(newsletter)
        parsed = newsletter_time(newsletter_value(newsletter, :parsed_at))
        [date ? 0 : 1, date ? -date.jd : 0, -(parsed ? parsed.to_i : 0)]
      end

      def newsletter_parsed_time(newsletter)
        newsletter_time(newsletter_value(newsletter, :parsed_at))
      end

      def newsletter_found_line(bucket, kind:)
        return nil unless bucket

        total = bucket[:total].to_i
        other_years = bucket[:other_years].to_i
        return nil if total <= 0 && other_years <= 0

        word = found_kind_word(kind, total.positive? ? total : other_years)
        return other_years_only_line(kind: kind, other_years: other_years, word: word) if total <= 0

        known = known_found_segments(bucket, kind: kind)
        segments = known.map { |seg| newsletter_found_segment(seg, known_size: known.size, total: total) }
        { kind: kind, total: total, prefix: "#{total} #{word}",
          shorthand: segments.size == 1 && known.first[2] == total, segments: segments,
          other_years_note: format_other_years_note(other_years) }
      end

      def found_kind_word(kind, count)
        singular, plural = kind == :events ? %w[event events] : %w[routine routines]
        count == 1 ? singular : plural
      end

      def other_years_only_line(kind:, other_years:, word:)
        { kind: kind, total: 0, prefix: "#{other_years} #{word} (other years)",
          shorthand: false, segments: [], other_years_note: nil }
      end

      def known_found_segments(bucket, kind:)
        definitions = kind == :events ? EVENT_FOUND_SEGMENTS : ROUTINE_FOUND_SEGMENTS
        definitions.filter_map do |key, label|
          count = bucket[key.to_sym].to_i
          [key, label, count] if count.positive?
        end
      end

      def format_other_years_note(count)
        return nil unless count.positive?

        "+#{count} other #{count == 1 ? "year" : "years"}"
      end

      def newsletter_found_segment(segment, known_size:, total:)
        key, label, count = segment
        shorthand = known_size == 1 && count == total
        text = if shorthand
                 total == 1 ? label : "all #{label}"
               else
                 "#{count} #{label}"
               end
        { key: key, count: count, label: label, text: text }
      end

      def newsletter_time(value)
        return value.getlocal if value.respond_to?(:getlocal)
        return value.to_time.getlocal if value.respond_to?(:to_time)

        nil
      rescue StandardError
        nil
      end

      class << self
        private :newsletter_value, :newsletter_effective_date, :newsletter_sort_key,
                :newsletter_parsed_time, :newsletter_found_line, :found_kind_word,
                :other_years_only_line, :known_found_segments, :format_other_years_note,
                :newsletter_found_segment, :newsletter_time
      end
    end # rubocop:enable Metrics/ModuleLength
  end
end
