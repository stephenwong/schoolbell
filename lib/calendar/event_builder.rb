# frozen_string_literal: true

require "date"
require "google/apis/calendar_v3"
require_relative "field_lookup"

module SchoolBell
  module Calendar
    class InvalidEventError < StandardError; end

    class EventBuilder
      DEFAULT_DURATION_SECONDS = 3600
      URL_PATTERN = %r{(?:https?://|www\.)\S+}i

      def initialize(calendar_timezone:)
        @calendar_timezone = calendar_timezone
      end

      def build(data)
        start_dt, end_dt = build_event_times(data)

        Google::Apis::CalendarV3::Event.new(
          summary: FieldLookup.field(data, :title).to_s.strip,
          location: FieldLookup.non_empty_str(data, :location),
          description: build_description(data),
          start: start_dt,
          end: end_dt
        )
      end

      private

      def build_event_times(data)
        start_date_str = FieldLookup.non_empty_str(data, :start_date)
        validate_start_date!(start_date_str)
        end_date_str = FieldLookup.non_empty_str(data, :end_date)
        start_time_str = FieldLookup.non_empty_str(data, :start_time)
        end_time_str = FieldLookup.non_empty_str(data, :end_time)

        if FieldLookup.field(data, :all_day) || start_time_str.nil?
          build_all_day_times(start_date_str, end_date_str)
        else
          build_timed_event_times(start_date_str, end_date_str, start_time_str, end_time_str)
        end
      end

      def validate_start_date!(start_date_str)
        raise InvalidEventError, "Event start_date is required" if start_date_str.nil?

        Date.parse(start_date_str)
      rescue Date::Error, TypeError
        raise InvalidEventError, "Event start_date is invalid: #{start_date_str}"
      end

      def build_all_day_times(start_date_str, end_date_str)
        target_date = end_date_str || start_date_str
        begin
          exclusive_end = (Date.parse(target_date) + 1).iso8601
        rescue Date::Error, TypeError
          raise InvalidEventError, "Event end_date is invalid: #{target_date}"
        end
        [
          Google::Apis::CalendarV3::EventDateTime.new(date: start_date_str),
          Google::Apis::CalendarV3::EventDateTime.new(date: exclusive_end)
        ]
      end

      def build_timed_event_times(start_date_str, end_date_str, start_time_str, end_time_str)
        normalized_start = normalize_time(start_time_str)
        start_iso = "#{start_date_str}T#{normalized_start}"
        multi_day = !end_date_str.nil? && end_date_str != start_date_str
        normalized_end = normalize_time(end_time_str) if end_time_str
        effective_end = (normalized_end if normalized_end && (multi_day || normalized_end > normalized_start))
        end_iso = if effective_end
                    "#{end_date_str || start_date_str}T#{effective_end}"
                  else
                    compute_default_end_datetime(start_date_str, start_time_str)
                  end

        [
          Google::Apis::CalendarV3::EventDateTime.new(date_time: start_iso, time_zone: @calendar_timezone),
          Google::Apis::CalendarV3::EventDateTime.new(date_time: end_iso, time_zone: @calendar_timezone)
        ]
      end

      def compute_default_end_datetime(start_date_str, start_time_str)
        date = Date.parse(start_date_str)
        hour, minute = parse_hour_minute(start_time_str)
        wall_time = Time.utc(date.year, date.month, date.day, hour, minute, 0) + DEFAULT_DURATION_SECONDS
        wall_time.strftime("%Y-%m-%dT%H:%M:00")
      end

      def normalize_time(time_str)
        hour, minute = parse_hour_minute(time_str)
        format("%<h>02d:%<m>02d:00", h: hour, m: minute)
      end

      def parse_hour_minute(time_str)
        parts = time_str.split(":")
        [parts[0].to_i, parts[1].to_i]
      end

      def build_description(data)
        lines = []
        years = Array(FieldLookup.field(data, :year_groups)).map { |y| y.to_s.strip }.reject(&:empty?)
        lines << "Year Groups: #{years.join(", ")}" unless years.empty?
        append_action_line(lines, data)
        append_source_line(lines, data)
        lines.join("\n")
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
        text.to_s.gsub(URL_PATTERN, "").gsub(/\s+/, " ").strip
      end
    end
  end
end
