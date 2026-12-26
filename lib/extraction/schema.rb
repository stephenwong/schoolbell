# frozen_string_literal: true

module SchoolBell
  module Extraction
    # The shape a model must answer in, as a strict JSON schema: every field is listed
    # as required and nothing else is allowed. A field that can be blank says so in
    # its type.
    module Schema
      def self.object(properties)
        { "type" => "object", "properties" => properties, "required" => properties.keys.freeze,
          "additionalProperties" => false }.freeze
      end

      def self.array(items) = { "type" => "array", "items" => items }.freeze
      private_class_method :object, :array

      STRING_FIELD = { "type" => "string" }.freeze
      NULLABLE_STRING_FIELD = { "type" => %w[string null].freeze }.freeze
      STRING_ARRAY_FIELD = array(STRING_FIELD)

      EVENT_PROPERTIES = {
        "title" => STRING_FIELD,
        "start_date" => STRING_FIELD,
        "end_date" => NULLABLE_STRING_FIELD,
        "start_time" => NULLABLE_STRING_FIELD,
        "end_time" => NULLABLE_STRING_FIELD,
        "all_day" => { "type" => "boolean" }.freeze,
        "year_groups" => STRING_ARRAY_FIELD,
        "location" => NULLABLE_STRING_FIELD,
        "action_required" => NULLABLE_STRING_FIELD,
        "deadline" => NULLABLE_STRING_FIELD,
        "prep_notes" => NULLABLE_STRING_FIELD,
        "prep_idea" => NULLABLE_STRING_FIELD,
        "confidence" => { "type" => "number" }.freeze,
        "source_quote" => STRING_FIELD,
        "section_name" => NULLABLE_STRING_FIELD
      }.freeze

      ROUTINE_PROPERTIES = {
        "title" => STRING_FIELD,
        "year_groups" => STRING_ARRAY_FIELD,
        "days_of_week" => STRING_ARRAY_FIELD,
        "effective_label" => NULLABLE_STRING_FIELD,
        "start_date" => NULLABLE_STRING_FIELD,
        "end_date" => NULLABLE_STRING_FIELD,
        "source_quote" => STRING_FIELD,
        "section_name" => NULLABLE_STRING_FIELD,
        "confidence" => { "type" => "number" }.freeze
      }.freeze

      RESPONSE_SCHEMA = object(
        {
          "newsletter_title" => STRING_FIELD,
          "newsletter_date" => NULLABLE_STRING_FIELD,
          "events" => array(object(EVENT_PROPERTIES)),
          "routines" => array(object(ROUTINE_PROPERTIES))
        }.freeze
      )
    end
  end
end
