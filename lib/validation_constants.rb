# frozen_string_literal: true

module SchoolBell
  module ValidationConstants
    MAX_TITLE_LENGTH = 200
    MAX_LOCATION_LENGTH = 200
    MAX_YEAR_GROUPS = 20
    MAX_YEAR_GROUP_LENGTH = 50
    ISO_DATE_REGEX = /\A\d{4}-\d{2}-\d{2}\z/
    TIME_REGEX = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/
    WEEKDAYS = %w[MO TU WE TH FR].freeze
    WEEKDAY_TO_WDAY = { "MO" => 1, "TU" => 2, "WE" => 3, "TH" => 4, "FR" => 5 }.freeze
    WDAY_TO_WEEKDAY = { 1 => "MO", 2 => "TU", 3 => "WE", 4 => "TH", 5 => "FR" }.freeze
    DEFAULT_REMINDER_TIME = "07:00"
    # Extracted AI output allows longer labels than the manual admin form.
    MAX_EXTRACTED_EFFECTIVE_LABEL_LENGTH = 100
    MAX_MANUAL_EFFECTIVE_LABEL_LENGTH = 80
  end
end
