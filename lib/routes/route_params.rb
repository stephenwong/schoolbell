# frozen_string_literal: true

require_relative "../extraction/sanitizer"
require_relative "../validation_constants"
require_relative "../year_groups"

module SchoolBell
  module RouteParams
    TRUTHY_VALUES = %w[1 true].freeze
    MAX_RAW_TEXT_CHARS = 2048
    MAX_YEAR_GROUP_SPLITS = 100
    MAX_CHILD_ROWS = 20

    def sanitize_notice_params(params)
      start_date, end_date = normalize_date_range(params)
      start_time = valid_time(params["start_time"])
      end_time = valid_time(params["end_time"])
      same_day = end_date.nil? || end_date == start_date
      end_time = ValidationConstants.clamp_end_time(start_time, end_time, same_day: same_day)

      {
        "title" => clean_notice_text(params["title"], ValidationConstants::MAX_TITLE_LENGTH),
        "start_date" => start_date,
        "end_date" => end_date,
        "start_time" => start_time,
        "end_time" => end_time,
        "all_day" => TRUTHY_VALUES.include?(params["all_day"]),
        "year_groups" => sanitize_year_groups(params["year_groups"]),
        "location" => empty_to_nil(clean_notice_text(params["location"], ValidationConstants::MAX_LOCATION_LENGTH)),
        "action_required" => TRUTHY_VALUES.include?(params["action_required"]),
        "deadline" => valid_iso_date(params["deadline"])
      }
    end

    def sanitize_routine_params(params)
      start_date, end_date = normalize_date_range(params)

      {
        "title" => clean_notice_text(params["title"], ValidationConstants::MAX_TITLE_LENGTH),
        "year_groups" => sanitize_year_groups(params["year_groups"]),
        "days_of_week" => sanitize_days_of_week(params["days_of_week"]),
        "effective_label" => empty_to_nil(
          clean_notice_text(params["effective_label"], ValidationConstants::MAX_MANUAL_EFFECTIVE_LABEL_LENGTH)
        ),
        "start_date" => start_date,
        "end_date" => end_date,
        "reminder_time" => valid_time(params["reminder_time"]) || ValidationConstants::DEFAULT_REMINDER_TIME
      }
    end

    def normalize_date_range(params)
      start_date = valid_iso_date(params["start_date"]) || ""
      end_date = ValidationConstants.clamp_end_date(start_date, valid_iso_date(params["end_date"]))
      [start_date, end_date]
    end

    def sanitize_children_params(raw)
      return [] unless raw.is_a?(Array)

      raw.first(MAX_CHILD_ROWS).filter_map do |row|
        next unless row.is_a?(Hash)

        name = clean_notice_text(row["name"] || row[:name], ValidationConstants::MAX_CHILD_NAME_LENGTH)
        year = safe_utf8(row["year_group"] || row[:year_group]).strip
        next if name.empty? || !YearGroups::PRIMARY_YEAR_GROUPS.include?(year)

        { name: name, year_group: year }
      end
    end

    def sanitize_days_of_week(raw)
      Array(raw).map { |day| safe_utf8(day).strip.upcase }
                .select { |day| ValidationConstants::WEEKDAYS.include?(day) }
                .uniq
    end

    def safe_utf8(val)
      val.to_s.dup.force_encoding(Encoding::UTF_8).scrub("")
    end

    def clean_notice_text(val, max_length)
      cleaned = safe_utf8(val)[0, MAX_RAW_TEXT_CHARS]
                .gsub(Extraction::Sanitizer::CONTROL_AND_BIDI_REGEX, "")
      Extraction::Sanitizer.strip_html_tags(cleaned)
                           .gsub(/[[:cntrl:]]/, " ")
                           .strip[0, max_length].to_s.strip
    end

    def sanitize_year_groups(raw)
      raw_str = case raw
                when Array then raw.map { |g| safe_utf8(g) }.join(",")
                when Hash then ""
                else safe_utf8(raw)
                end
      raw_str[0, MAX_RAW_TEXT_CHARS].split(",", MAX_YEAR_GROUP_SPLITS)
                                    .map { |g| clean_notice_text(g, ValidationConstants::MAX_YEAR_GROUP_LENGTH) }
                                    .reject(&:empty?).first(ValidationConstants::MAX_YEAR_GROUPS)
    end

    def valid_iso_date(val)
      ValidationConstants.normalize_iso_date(safe_utf8(val).strip)
    end

    def valid_time(val)
      ValidationConstants.normalize_time(safe_utf8(val).strip)
    end

    def empty_to_nil(val)
      str = safe_utf8(val).strip
      str.empty? ? nil : str
    end
  end
end
