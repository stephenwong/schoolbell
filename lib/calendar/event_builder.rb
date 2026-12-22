# frozen_string_literal: true

require "date"
require "google/apis/calendar_v3"
require_relative "field_lookup"
require_relative "text_cleaner"
require_relative "wall_clock"

module SchoolBell
  module Calendar
    class EventBuilder
      DEFAULT_DURATION_SECONDS = 3600
      URL_PATTERN = TextCleaner::URL_PATTERN

      def initialize(calendar_timezone:)
        @calendar_timezone = calendar_timezone
      end

      def build(data)
        start_dt, end_dt = build_event_times(data)

        Google::Apis::CalendarV3::Event.new(
          summary: build_summary(data),
          location: build_location(data),
          description: build_description(data),
          start: start_dt,
          end: end_dt
        )
      end

      private

      def build_event_times(data)
        start_date_str = FieldLookup.non_empty_str(data, :start_date)
        parsed_start = validate_start_date!(start_date_str)
        end_date_str = FieldLookup.non_empty_str(data, :end_date)
        parsed_end = parse_end_date(end_date_str)
        if parsed_end && parsed_end < parsed_start
          raise InvalidEventError, "Event end_date is before start_date: #{end_date_str}"
        end

        start_time_str = FieldLookup.non_empty_str(data, :start_time)
        end_time_str = FieldLookup.non_empty_str(data, :end_time)

        if FieldLookup.field(data, :all_day) || start_time_str.nil?
          build_all_day_times(parsed_start, parsed_end)
        else
          build_timed_event_times(parsed_start, parsed_end, start_time_str, end_time_str)
        end
      end

      def validate_start_date!(start_date_str)
        raise InvalidEventError, "Event start_date is required" if start_date_str.nil?

        WallClock.parse_iso_date!(start_date_str, error_message: "Event start_date is invalid: #{start_date_str}")
      end

      def parse_end_date(end_date_str)
        return nil if end_date_str.nil?

        WallClock.parse_iso_date!(end_date_str, error_message: "Event end_date is invalid: #{end_date_str}")
      end

      def build_all_day_times(parsed_start, parsed_end)
        target_date = parsed_end || parsed_start
        exclusive_end = target_date + 1
        raise InvalidEventError, "Event end_date is invalid: #{target_date.iso8601}" if exclusive_end.year > 9999

        [
          Google::Apis::CalendarV3::EventDateTime.new(date: parsed_start.iso8601),
          Google::Apis::CalendarV3::EventDateTime.new(date: exclusive_end.iso8601)
        ]
      end

      def build_timed_event_times(parsed_start, parsed_end, start_time_str, end_time_str)
        normalized_start = normalize_time(start_time_str)
        start_iso = "#{parsed_start.iso8601}T#{normalized_start}"
        multi_day = !parsed_end.nil? && parsed_end > parsed_start
        normalized_end = normalize_time(end_time_str) if end_time_str
        effective_end = (normalized_end if normalized_end && (multi_day || normalized_end > normalized_start))
        end_iso = if effective_end
                    "#{(parsed_end || parsed_start).iso8601}T#{effective_end}"
                  elsif multi_day
                    compute_default_end_datetime(parsed_end, start_time_str)
                  else
                    compute_default_end_datetime(parsed_start, start_time_str)
                  end

        [
          Google::Apis::CalendarV3::EventDateTime.new(date_time: start_iso, time_zone: @calendar_timezone),
          Google::Apis::CalendarV3::EventDateTime.new(date_time: end_iso, time_zone: @calendar_timezone)
        ]
      end

      def compute_default_end_datetime(date, start_time_str)
        hour, minute = WallClock.parse_hour_minute(start_time_str)
        WallClock.format(date, hour, minute, offset_seconds: DEFAULT_DURATION_SECONDS)
      end

      def build_location(data)
        raw = FieldLookup.non_empty_str(data, :location)
        return nil if raw.nil?

        cleaned = TextCleaner.clean(raw)
        cleaned.empty? ? nil : cleaned
      end

      def normalize_time(time_str)
        hour, minute = WallClock.parse_hour_minute(time_str)
        format("%<h>02d:%<m>02d:00", h: hour, m: minute)
      end

      def build_summary(data)
        title = FieldLookup.field(data, :title).to_s.strip
        names = matching_children(data).map { |child| child[:name] }.uniq
        names.empty? ? title : "#{title} (#{names.join(", ")})"
      end

      def build_description(data)
        lines = []
        children = matching_children(data)
        if children.any?
          lines << "For: #{children.map { |child| for_line_entry(child) }.join(", ")}"
        else
          years = FieldLookup.clean_list(FieldLookup.field(data, :year_groups))
          lines << "Year Groups: #{years.join(", ")}" unless years.empty?
        end
        append_action_line(lines, data)
        append_source_line(lines, data)
        lines.join("\n")
      end

      def for_line_entry(child)
        child[:year_group].empty? ? child[:name] : "#{child[:name]} (#{child[:year_group]})"
      end

      def matching_children(data)
        Array(FieldLookup.field(data, :matching_children)).filter_map do |child|
          next unless child.is_a?(Hash)

          name = TextCleaner.clean(child[:name] || child["name"])
          next if name.empty?

          { name: name, year_group: TextCleaner.clean(child[:year_group] || child["year_group"]) }
        end.uniq
      end

      def append_action_line(lines, data)
        return unless FieldLookup.field(data, :action_required)

        deadline = FieldLookup.non_empty_str(data, :deadline)
        lines << (deadline ? "Action Required: Yes (Deadline: #{deadline})" : "Action Required: Yes")
      end

      def append_source_line(lines, data)
        quote = sanitize_text(FieldLookup.field(data, :source_quote))
        page = FieldLookup.field(data, :page_number)

        if !quote.empty? && page
          lines << "Source (Page #{page}): \"#{quote}\""
        elsif !quote.empty?
          lines << "Source: \"#{quote}\""
        elsif page
          lines << "Source: Page #{page}"
        end
      end

      def sanitize_text(text)
        TextCleaner.clean(text)
      end
    end
  end
end
