# frozen_string_literal: true

module SchoolBell
  module Extraction
    module Schema
      STRING_FIELD = { "type" => "STRING" }.freeze
      NULLABLE_STRING_FIELD = { "type" => "STRING", "nullable" => true }.freeze
      STRING_ARRAY_FIELD = {
        "type" => "ARRAY",
        "items" => STRING_FIELD
      }.freeze

      EVENT_PROPERTIES = {
        "title" => STRING_FIELD,
        "start_date" => STRING_FIELD,
        "end_date" => NULLABLE_STRING_FIELD,
        "start_time" => NULLABLE_STRING_FIELD,
        "end_time" => NULLABLE_STRING_FIELD,
        "all_day" => { "type" => "BOOLEAN" }.freeze,
        "year_groups" => STRING_ARRAY_FIELD,
        "location" => NULLABLE_STRING_FIELD,
        "action_required" => NULLABLE_STRING_FIELD,
        "deadline" => NULLABLE_STRING_FIELD,
        "confidence" => { "type" => "NUMBER" }.freeze,
        "source_quote" => STRING_FIELD,
        "section_name" => NULLABLE_STRING_FIELD
      }.freeze

      EVENT_REQUIRED = %w[
        title
        start_date
        all_day
        year_groups
        confidence
        source_quote
      ].freeze

      ROUTINE_PROPERTIES = {
        "title" => STRING_FIELD,
        "year_groups" => STRING_ARRAY_FIELD,
        "days_of_week" => STRING_ARRAY_FIELD,
        "effective_label" => NULLABLE_STRING_FIELD,
        "start_date" => NULLABLE_STRING_FIELD,
        "end_date" => NULLABLE_STRING_FIELD,
        "source_quote" => STRING_FIELD,
        "section_name" => NULLABLE_STRING_FIELD,
        "confidence" => { "type" => "NUMBER" }.freeze
      }.freeze

      ROUTINE_REQUIRED = %w[
        title
        year_groups
        days_of_week
        source_quote
        confidence
      ].freeze

      RESPONSE_SCHEMA = {
        "type" => "OBJECT",
        "required" => %w[newsletter_title events].freeze,
        "properties" => {
          "newsletter_title" => STRING_FIELD,
          "newsletter_date" => NULLABLE_STRING_FIELD,
          "events" => {
            "type" => "ARRAY",
            "items" => {
              "type" => "OBJECT",
              "required" => EVENT_REQUIRED,
              "properties" => EVENT_PROPERTIES
            }.freeze
          }.freeze,
          "routines" => {
            "type" => "ARRAY",
            "items" => {
              "type" => "OBJECT",
              "required" => ROUTINE_REQUIRED,
              "properties" => ROUTINE_PROPERTIES
            }.freeze
          }.freeze
        }.freeze
      }.freeze
    end
  end
end
