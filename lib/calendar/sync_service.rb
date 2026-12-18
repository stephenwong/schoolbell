# frozen_string_literal: true

require "date"
require "google/apis/calendar_v3"

module SchoolBell
  module Calendar
    class SyncService
      DETACHED_STATUS_CODES = [404, 410].freeze
      DEFAULT_DURATION_SECONDS = 3600
      URL_PATTERN = %r{(?:https?://|www\.)\S+}i

      def initialize(calendar_id: ENV.fetch("DEFAULT_CALENDAR_ID", "primary"),
                     calendar_timezone: ENV.fetch("CALENDAR_TIMEZONE", "Australia/Sydney"),
                     service: nil)
        @calendar_id = calendar_id
        @calendar_timezone = calendar_timezone
        @service = service || Google::Apis::CalendarV3::CalendarService.new
      end

      def sync_event(event)
        data = event || {}
        gcal_event = build_google_event(data)
        cal_event_id = non_empty_str(data, :cal_event_id)

        if cal_event_id
          patch_existing_event(cal_event_id, gcal_event)
        else
          insert_new_event(gcal_event)
        end
      end

      private

      def insert_new_event(gcal_event)
        result = @service.insert_event(@calendar_id, gcal_event)
        {
          sync_status: "synced",
          cal_event_id: result.id,
          html_link: result.html_link
        }
      end

      def patch_existing_event(cal_event_id, gcal_event)
        result = @service.patch_event(@calendar_id, cal_event_id, gcal_event)
        {
          sync_status: "updated",
          cal_event_id: result.id || cal_event_id,
          html_link: result.html_link
        }
      rescue Google::Apis::ClientError => e
        raise unless DETACHED_STATUS_CODES.include?(e.status_code)

        { sync_status: "detached", cal_event_id: cal_event_id }
      end

      def build_google_event(data)
        start_dt, end_dt = build_event_times(data)

        Google::Apis::CalendarV3::Event.new(
          summary: field(data, :title).to_s.strip,
          location: non_empty_str(data, :location),
          description: build_description(data),
          start: start_dt,
          end: end_dt
        )
      end

      def build_event_times(data)
        start_date_str = non_empty_str(data, :start_date)
        end_date_str = non_empty_str(data, :end_date)
        start_time_str = non_empty_str(data, :start_time)
        end_time_str = non_empty_str(data, :end_time)

        if field(data, :all_day) || start_time_str.nil?
          build_all_day_times(start_date_str, end_date_str)
        else
          build_timed_event_times(start_date_str, end_date_str, start_time_str, end_time_str)
        end
      end

      def build_all_day_times(start_date_str, end_date_str)
        exclusive_end = (Date.parse(end_date_str || start_date_str) + 1).iso8601
        [
          Google::Apis::CalendarV3::EventDateTime.new(date: start_date_str),
          Google::Apis::CalendarV3::EventDateTime.new(date: exclusive_end)
        ]
      end

      def build_timed_event_times(start_date_str, end_date_str, start_time_str, end_time_str)
        start_iso = "#{start_date_str}T#{normalize_time(start_time_str)}"
        end_iso = if end_time_str
                    "#{end_date_str || start_date_str}T#{normalize_time(end_time_str)}"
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
        years = Array(field(data, :year_groups)).map { |y| y.to_s.strip }.reject(&:empty?)
        lines << "Year Groups: #{years.join(", ")}" unless years.empty?
        append_action_line(lines, data)
        append_source_line(lines, data)
        lines.join("\n")
      end

      def append_action_line(lines, data)
        return unless field(data, :action_required)

        deadline = non_empty_str(data, :deadline)
        lines << (deadline ? "Action Required: Yes (Deadline: #{deadline})" : "Action Required: Yes")
      end

      def append_source_line(lines, data)
        quote = sanitize_text(field(data, :source_quote))
        page = field(data, :page_number)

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

      def non_empty_str(data, key)
        val = field(data, key)&.to_s&.strip
        val.nil? || val.empty? ? nil : val
      end

      def field(data, key)
        data.fetch(key) { data[key.to_s] }
      end
    end
  end
end
