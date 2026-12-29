# frozen_string_literal: true

require "date"

module SchoolBell
  module ValidationConstants
    MAX_NEWSLETTER_HTML_BYTES = 5 * 1024 * 1024
    # Broader than TextScrub::CONTROL_AND_BIDI_REGEX (the Sanitizer lane,
    # which omits U+200E/U+200F/U+FEFF): the newsletter heading bypasses
    # the Sanitizer, so this broader set is its sole control/bidi guard.
    CONTROL_AND_BIDI_REGEX = /[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u200E\u200F\u202A-\u202E\u2066-\u2069\uFEFF]/
    MAX_TITLE_LENGTH = 200
    MAX_LOCATION_LENGTH = 200
    MAX_PREP_NOTES_LENGTH = 500
    MAX_PREP_IDEA_LENGTH = 120
    MAX_ACTION_LENGTH = 500
    MAX_YEAR_GROUPS = 20
    MAX_YEAR_GROUP_LENGTH = 50
    MAX_CHILDREN = 6
    MAX_CHILD_NAME_LENGTH = 30
    MAX_HIDDEN_WORDS = 30
    MAX_HIDDEN_WORD_LENGTH = 40
    MAX_NO_SCHOOL_DATES = 30
    # So that a mistyped year can't silence a whole year of reminders.
    MAX_NO_SCHOOL_DAYS = 60
    MAX_NO_SCHOOL_LABEL_LENGTH = 60
    MAX_MENTIONS = 5
    ISO_DATE_REGEX = /\A\d{4}-\d{2}-\d{2}\z/
    # What the date boxes accept, so that a year typed as "27" isn't saved as 0027.
    EARLIEST_TYPED_DATE = "2000-01-01"
    LATEST_TYPED_DATE = "2099-12-31"
    TIME_REGEX = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/
    WEEKDAYS = %w[MO TU WE TH FR].freeze
    WEEKDAY_TO_WDAY = { "MO" => 1, "TU" => 2, "WE" => 3, "TH" => 4, "FR" => 5 }.freeze
    WDAY_TO_WEEKDAY = { 1 => "MO", 2 => "TU", 3 => "WE", 4 => "TH", 5 => "FR" }.freeze
    DEFAULT_REMINDER_TIME = "07:00"
    # A routine's evening reminder, the day before (BL-008).
    DEFAULT_EVENING_TIME = "19:30"
    EARLIEST_EVENING_TIME = "12:00"
    NO_EVENING_REMINDER = "none"
    MIDNIGHT = "00:00"
    REVIEW_THRESHOLD = 0.7
    # Extracted AI output allows longer labels than the manual admin form.
    MAX_EXTRACTED_EFFECTIVE_LABEL_LENGTH = 100
    MAX_MANUAL_EFFECTIVE_LABEL_LENGTH = 80

    module_function

    def scrub_utf8_copy(value)
      value.b.force_encoding(Encoding::UTF_8).scrub("")
    end

    def normalize_iso_date(str)
      return nil unless ISO_DATE_REGEX.match?(str)

      Date.iso8601(str).iso8601
    rescue Date::Error
      nil
    end

    def normalize_time(str)
      TIME_REGEX.match?(str) ? str : nil
    end

    def clamp_end_date(start_date, end_date)
      return nil if !start_date.to_s.empty? && end_date && end_date < start_date

      end_date
    end

    # Drops an end that is before the start. Midnight is the end of the day.
    def clamp_end_time(start_time, end_time, same_day:)
      return end_time unless same_day && start_time && end_time && end_time <= start_time

      end_time if end_time == MIDNIGHT && start_time != MIDNIGHT
    end
  end
end
