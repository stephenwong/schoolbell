# frozen_string_literal: true

require "date"
require "json"
require_relative "extraction/sanitizer"
require_relative "routes/route_params"
require_relative "validation_constants"

module SchoolBell
  module AppHelpers
    include RouteParams

    SAMPLE_JSON_PATH = File.expand_path("../data/sample_extracted.json", __dir__)
    TRUTHY_VALUES = RouteParams::TRUTHY_VALUES
    MAX_RAW_TEXT_CHARS = RouteParams::MAX_RAW_TEXT_CHARS
    MAX_YEAR_GROUP_SPLITS = RouteParams::MAX_YEAR_GROUP_SPLITS
    MAX_TITLE_LENGTH = ValidationConstants::MAX_TITLE_LENGTH
    MAX_LOCATION_LENGTH = ValidationConstants::MAX_LOCATION_LENGTH
    MAX_YEAR_GROUPS = ValidationConstants::MAX_YEAR_GROUPS
    MAX_YEAR_GROUP_LENGTH = ValidationConstants::MAX_YEAR_GROUP_LENGTH
    ISO_DATE_REGEX = ValidationConstants::ISO_DATE_REGEX
    TIME_REGEX = ValidationConstants::TIME_REGEX
    FINGERPRINT_REGEX = /\A[a-f0-9]{64}\z/

    def self.sample_json
      @sample_json ||= JSON.parse(File.read(SAMPLE_JSON_PATH)).freeze
    end

    def self.demo_events_template
      @demo_events_template ||= begin
        raw = AppHelpers.sample_json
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
  end
end
