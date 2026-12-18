# frozen_string_literal: true

module SchoolBell
  module Extraction
    module Schema
      EVENT_PROPERTIES = {
        "title" => { "type" => "STRING" }.freeze,
        "start_date" => { "type" => "STRING" }.freeze,
        "end_date" => { "type" => "STRING", "nullable" => true }.freeze,
        "start_time" => { "type" => "STRING", "nullable" => true }.freeze,
        "end_time" => { "type" => "STRING", "nullable" => true }.freeze,
        "all_day" => { "type" => "BOOLEAN" }.freeze,
        "year_groups" => {
          "type" => "ARRAY",
          "items" => { "type" => "STRING" }.freeze
        }.freeze,
        "location" => { "type" => "STRING", "nullable" => true }.freeze,
        "action_required" => { "type" => "STRING", "nullable" => true }.freeze,
        "deadline" => { "type" => "STRING", "nullable" => true }.freeze,
        "confidence" => { "type" => "NUMBER" }.freeze,
        "source_quote" => { "type" => "STRING" }.freeze,
        "page_number" => { "type" => "INTEGER" }.freeze
      }.freeze

      EVENT_REQUIRED = %w[
        title
        start_date
        all_day
        year_groups
        confidence
        source_quote
        page_number
      ].freeze

      RESPONSE_SCHEMA = {
        "type" => "OBJECT",
        "required" => %w[newsletter_title events].freeze,
        "properties" => {
          "newsletter_title" => { "type" => "STRING" }.freeze,
          "events" => {
            "type" => "ARRAY",
            "items" => {
              "type" => "OBJECT",
              "required" => EVENT_REQUIRED,
              "properties" => EVENT_PROPERTIES
            }.freeze
          }.freeze
        }.freeze
      }.freeze
    end
  end
end
