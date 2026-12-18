# frozen_string_literal: true

require "json"
require_relative "extraction/sanitizer"

module SchoolBell
  module AppHelpers
    SAMPLE_JSON_PATH = File.expand_path("../public/sample_extracted.json", __dir__)
    TRUTHY_VALUES = %w[1 true].freeze

    def low_confidence?(confidence)
      confidence.to_f < Extraction::Sanitizer::REVIEW_THRESHOLD
    end

    def load_demo_events
      raw = JSON.parse(File.read(SAMPLE_JSON_PATH))
      Array(raw["events"]).each_with_index.map do |ev, idx|
        {
          id: "demo-#{idx + 1}", title: ev["title"], start_date: ev["start_date"], end_date: ev["end_date"],
          start_time: ev["start_time"], end_time: ev["end_time"], all_day: ev["all_day"] == true,
          year_groups: Array(ev["year_groups"]), location: ev["location"],
          action_required: ev["action_required"] == true, deadline: ev["deadline"],
          confidence: ev["confidence"].to_f, needs_review: low_confidence?(ev["confidence"]),
          source_quote: ev["source_quote"], section_name: ev["section_name"], status: "pending"
        }
      end
    end

    def build_sync_service_for(sub)
      refreshed = deps[:oauth].refresh_access_token(sub: sub)
      deps[:sync_service_factory].call(refreshed[:access_token])
    end

    def sanitize_notice_params(params)
      {
        "title" => params["title"].to_s.strip,
        "start_date" => params["start_date"].to_s.strip,
        "end_date" => empty_to_nil(params["end_date"]),
        "start_time" => empty_to_nil(params["start_time"]),
        "end_time" => empty_to_nil(params["end_time"]),
        "all_day" => TRUTHY_VALUES.include?(params["all_day"]),
        "year_groups" => params["year_groups"].to_s.split(",").map(&:strip).reject(&:empty?),
        "location" => empty_to_nil(params["location"]),
        "action_required" => TRUTHY_VALUES.include?(params["action_required"]),
        "deadline" => empty_to_nil(params["deadline"])
      }
    end

    def empty_to_nil(val)
      str = val.to_s.strip
      str.empty? ? nil : str
    end
  end
end
