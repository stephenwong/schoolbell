# frozen_string_literal: true

require "date"
require_relative "../field_lookup"
require_relative "../prep_details"
require_relative "../validation_constants"
require_relative "matching_children"
require_relative "text_cleaner"
require_relative "wall_clock"

module SchoolBell
  module Calendar
    class EventBuilder
      include MatchingChildren

      DEFAULT_DURATION_SECONDS = 3600

      def initialize(calendar_timezone:)
        @calendar_timezone = calendar_timezone
      end

      # Returns a plain camelCase hash (BL-021 Phase 3a).
      def build(data)
        start_dt, end_dt = build_event_times(data)
        children = matching_children(data)

        event = {
          "summary" => build_summary(data, children),
          "start" => start_dt,
          "end" => end_dt
        }
        # Always present (even when blank): on PATCH an omitted field means
        # "leave unchanged" in the Calendar API, while null or "" clears it —
        # matching the pre-REST payloads (ADR-022). For the same reason, start
        # and end name the kind they don't use: Google refuses one with both.
        event["location"] = build_location(data)
        event["description"] = build_description(data, children)
        event
      end

      private

      def build_event_times(data)
        start_date_str = FieldLookup.non_empty_str(data, :start_date)
        parsed_start = validate_start_date!(start_date_str)
        end_date_str = FieldLookup.non_empty_str(data, :end_date)
        parsed_end = parse_end_date(end_date_str, label: "Event")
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
        raise InvalidEventError, "This event has no date. Edit it to add one first." if start_date_str.nil?

        WallClock.parse_iso_date!(start_date_str, error_message: "Event start_date is invalid: #{start_date_str}")
      end

      def build_all_day_times(parsed_start, parsed_end)
        target_date = parsed_end || parsed_start
        exclusive_end = target_date + 1
        raise InvalidEventError, "Event end_date is invalid: #{target_date.iso8601}" if exclusive_end.year > 9999

        [
          { "date" => parsed_start.iso8601, "dateTime" => nil, "timeZone" => nil },
          { "date" => exclusive_end.iso8601, "dateTime" => nil, "timeZone" => nil }
        ]
      end

      def build_timed_event_times(parsed_start, parsed_end, start_time_str, end_time_str)
        start_time = normalize_time(start_time_str)
        end_time = normalize_time(end_time_str) if end_time_str
        last_day = parsed_end || parsed_start
        same_day = last_day == parsed_start
        end_time = ValidationConstants.clamp_end_time(start_time, end_time, same_day: same_day)
        last_day += 1 if same_day && end_time == ValidationConstants::MIDNIGHT
        end_iso = end_time ? "#{last_day.iso8601}T#{end_time}:00" : compute_default_end_datetime(last_day, start_time)

        [
          { "dateTime" => "#{parsed_start.iso8601}T#{start_time}:00", "timeZone" => @calendar_timezone, "date" => nil },
          { "dateTime" => end_iso, "timeZone" => @calendar_timezone, "date" => nil }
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
        format("%<h>02d:%<m>02d", h: hour, m: minute)
      end

      def build_summary(data, children)
        title = FieldLookup.field(data, :title).to_s.strip
        names = children.map { |child| child[:name] }.uniq
        names.empty? ? title : "#{title} (#{names.join(", ")})"
      end

      def build_description(data, children)
        # First, because phones show only the first lines of a description.
        lines = [TextCleaner.clean(PrepDetails.line(data))].reject(&:empty?)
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

      def append_action_line(lines, data)
        deadline = FieldLookup.non_empty_str(data, :deadline)
        action = FieldLookup.field(data, :action_required)
        text = action && action_text(data)
        if text && !text.empty?
          lines << (deadline ? "Action required: #{text} (due #{deadline})" : "Action required: #{text}")
        elsif action
          lines << (deadline ? "Action Required: Yes (Deadline: #{deadline})" : "Action Required: Yes")
        elsif deadline
          lines << "Deadline: #{deadline}"
        end
      end

      # The parent's words, or else the newsletter's. Blank for a bare tick.
      def action_text(data)
        typed = TextCleaner.clean(FieldLookup.field(data, :own_action))
        return typed unless typed.empty?

        action = FieldLookup.field(data, :action_required)
        action.is_a?(String) ? TextCleaner.clean(action) : ""
      end

      def append_source_line(lines, data)
        quote = TextCleaner.clean(FieldLookup.field(data, :source_quote))
        page = FieldLookup.field(data, :page_number)

        if !quote.empty? && page
          lines << "Source (Page #{page}): \"#{quote}\""
        elsif !quote.empty?
          lines << "Source: \"#{quote}\""
        elsif page
          lines << "Source: Page #{page}"
        end
      end
    end
  end
end
