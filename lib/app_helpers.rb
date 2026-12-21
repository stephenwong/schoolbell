# frozen_string_literal: true

require "date"
require "json"
require_relative "extraction/sanitizer"
require_relative "validation_constants"

module SchoolBell
  module AppHelpers
    SAMPLE_JSON_PATH = File.expand_path("../data/sample_extracted.json", __dir__)
    TRUTHY_VALUES = %w[1 true].freeze
    MAX_RAW_TEXT_CHARS = 2048
    MAX_YEAR_GROUP_SPLITS = 100
    MAX_TITLE_LENGTH = ValidationConstants::MAX_TITLE_LENGTH
    MAX_LOCATION_LENGTH = ValidationConstants::MAX_LOCATION_LENGTH
    MAX_YEAR_GROUPS = ValidationConstants::MAX_YEAR_GROUPS
    MAX_YEAR_GROUP_LENGTH = ValidationConstants::MAX_YEAR_GROUP_LENGTH
    ISO_DATE_REGEX = ValidationConstants::ISO_DATE_REGEX
    TIME_REGEX = ValidationConstants::TIME_REGEX
    FINGERPRINT_REGEX = /\A[a-f0-9]{64}\z/

    def self.demo_events_template
      @demo_events_template ||= begin
        raw = JSON.parse(File.read(SAMPLE_JSON_PATH))
        Array(raw["events"]).each_with_index.map do |ev, idx|
          {
            id: "demo-#{idx + 1}", title: ev["title"], start_date: ev["start_date"], end_date: ev["end_date"],
            start_time: ev["start_time"], end_time: ev["end_time"], all_day: ev["all_day"] == true,
            year_groups: Array(ev["year_groups"]).freeze, location: ev["location"],
            action_required: ev["action_required"] == true, deadline: ev["deadline"],
            confidence: ev["confidence"].to_f,
            needs_review: ev["confidence"].to_f < Extraction::Sanitizer::REVIEW_THRESHOLD,
            source_quote: ev["source_quote"], section_name: ev["section_name"], status: "pending"
          }.freeze
        end.freeze
      end
    end

    def low_confidence?(confidence)
      confidence.to_f < Extraction::Sanitizer::REVIEW_THRESHOLD
    end

    def load_demo_events
      AppHelpers.demo_events_template.map { |ev| ev.merge(year_groups: ev[:year_groups].dup) }
    end

    def build_sync_service_for(sub)
      refreshed = deps[:oauth].refresh_access_token(sub: sub)
      deps[:sync_service_factory].call(refreshed[:access_token])
    end

    def sanitize_notice_params(params)
      start_date = valid_iso_date(params["start_date"]) || ""
      end_date = valid_iso_date(params["end_date"])
      end_date = nil if !start_date.empty? && end_date && end_date < start_date
      start_time = valid_time(params["start_time"])
      end_time = valid_time(params["end_time"])
      same_day = end_date.nil? || end_date == start_date
      end_time = nil if same_day && start_time && end_time && end_time <= start_time

      {
        "title" => clean_notice_text(params["title"], MAX_TITLE_LENGTH),
        "start_date" => start_date,
        "end_date" => end_date,
        "start_time" => start_time,
        "end_time" => end_time,
        "all_day" => TRUTHY_VALUES.include?(params["all_day"]),
        "year_groups" => sanitize_year_groups(params["year_groups"]),
        "location" => empty_to_nil(clean_notice_text(params["location"], MAX_LOCATION_LENGTH)),
        "action_required" => TRUTHY_VALUES.include?(params["action_required"]),
        "deadline" => valid_iso_date(params["deadline"])
      }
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
                                    .map { |g| clean_notice_text(g, MAX_YEAR_GROUP_LENGTH) }
                                    .reject(&:empty?).first(MAX_YEAR_GROUPS)
    end

    def valid_iso_date(val)
      str = safe_utf8(val).strip
      return nil unless ISO_DATE_REGEX.match?(str)

      Date.iso8601(str)
      str
    rescue Date::Error
      nil
    end

    def valid_time(val)
      str = safe_utf8(val).strip
      TIME_REGEX.match?(str) ? str : nil
    end

    def empty_to_nil(val)
      str = safe_utf8(val).strip
      str.empty? ? nil : str
    end
  end
end
