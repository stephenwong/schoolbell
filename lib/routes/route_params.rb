# frozen_string_literal: true

require_relative "../routine_days"
require_relative "../text_scrub"
require_relative "../validation_constants"
require_relative "../year_groups"

module SchoolBell
  module RouteParams
    TRUTHY_VALUES = %w[1 true].freeze
    MAX_RAW_TEXT_CHARS = 2048
    MAX_YEAR_GROUP_SPLITS = 100
    MAX_CHILD_ROWS = 20
    SAVED_TOGETHER = [%w[start_date end_date], %w[start_time end_time], %w[repeats month_week]].freeze
    DATE_FIELDS = %w[start_date end_date deadline].freeze
    NO_EVENING_BOX = "no_evening_reminder"

    private

    def sanitize_notice_params(params)
      start_date, end_date = normalize_date_range(params)
      start_time = valid_time(params["start_time"])
      end_time = valid_time(params["end_time"])
      same_day = end_date.nil? || end_date == start_date
      end_time = ValidationConstants.clamp_end_time(start_time, end_time, same_day: same_day)

      attrs = {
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
      # Left out rather than blanked for a form that has no such box.
      %w[own_action prep_notes no_school].each { |name| attrs[name] = send(name, params[name]) if params.key?(name) }
      attrs
    end

    def prep_notes(value)
      empty_to_nil(clean_notice_text(value, ValidationConstants::MAX_PREP_NOTES_LENGTH))
    end

    # Blank is no answer yet, which only a demo card sends.
    def no_school(value)
      TRUTHY_VALUES.include?(value) unless value.to_s.empty?
    end

    def own_action(value)
      empty_to_nil(clean_notice_text(value, ValidationConstants::MAX_ACTION_LENGTH))
    end

    # The "What's needed" box and the Action needed tick go together. Returns the
    # attributes and the list of changed fields, ready for only_changed.
    def link_action(attrs, changed)
      unless changed.is_a?(String)
        attrs = attrs.merge("action_required" => true) if attrs["own_action"]
        return [attrs, changed]
      end

      names = safe_utf8(changed).split(",")
      if names.include?("action_required") && !attrs["action_required"]
        [attrs.merge("own_action" => nil), (names | ["own_action"]).join(",")]
      elsif names.include?("own_action") && attrs["own_action"]
        [attrs.merge("action_required" => true), (names | ["action_required"]).join(",")]
      else
        [attrs, changed]
      end
    end

    def sanitize_routine_params(params)
      start_date, end_date = normalize_date_range(params)

      attrs = {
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
      box = "runs_without_school"
      attrs[box] = TRUTHY_VALUES.include?(params[box]) if params.key?(box)
      attrs["evening_time"] = evening_time(params) if params.key?("evening_time") || params.key?(NO_EVENING_BOX)
      attrs.merge(params.key?("repeats") ? repeat_choice(params) : {})
    end

    # Weekly unless it is one of the other choices.
    def repeat_choice(params)
      days = RoutineDays.new(%i[repeats month_week].to_h { |name| [name, safe_utf8(params[name.to_s])] })
      { "repeats" => days.repeats, "month_week" => days.month_week }
    end

    # A demo card sends back "none" as the time.
    def evening_time(params)
      none = ValidationConstants::NO_EVENING_REMINDER
      return none if TRUTHY_VALUES.include?(params[NO_EVENING_BOX]) || params["evening_time"] == none

      time = valid_time(params["evening_time"])
      time && time >= ValidationConstants::EARLIEST_EVENING_TIME ? time : ValidationConstants::DEFAULT_EVENING_TIME
    end

    # Drops the fields that weren't changed on the page (public/js/own-changes.js),
    # so an old page can't put old details back over newer ones.
    def only_changed(attrs, changed)
      return attrs unless changed.is_a?(String)

      names = safe_utf8(changed).split(",")
      # Its buttons stay ticked, but hidden, when a parent tries Monthly and goes back.
      names -= ["month_week"] unless names.include?("repeats") || attrs["repeats"] == RoutineDays::MONTHLY
      SAVED_TOGETHER.each { |pair| names |= pair if names.intersect?(pair) }
      # A typed start time doesn't show while the event is saved as all day.
      names |= ["all_day"] if names.include?("start_time") && attrs["start_time"]
      names |= ["evening_time"] if names.include?(NO_EVENING_BOX)
      attrs.slice(*names)
    end

    def normalize_date_range(params)
      start_date = valid_iso_date(params["start_date"]) || ""
      end_date = ValidationConstants.clamp_end_date(start_date, valid_iso_date(params["end_date"]))
      [start_date, end_date]
    end

    # A child without a school year is kept, so that the parent can be asked for it.
    def sanitize_children_params(raw)
      return [] unless raw.is_a?(Array)

      raw.first(MAX_CHILD_ROWS).filter_map do |row|
        next unless row.is_a?(Hash)

        name = clean_notice_text(row["name"] || row[:name], ValidationConstants::MAX_CHILD_NAME_LENGTH)
        year = safe_utf8(row["year_group"] || row[:year_group]).strip
        next if name.empty? || !["", *YearGroups::PRIMARY_YEAR_GROUPS].include?(year)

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
                .gsub(TextScrub::CONTROL_AND_BIDI_REGEX, "")
      TextScrub.strip_html_tags(cleaned)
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
      date = ValidationConstants.normalize_iso_date(safe_utf8(val).strip)
      date if date&.between?(ValidationConstants::EARLIEST_TYPED_DATE, ValidationConstants::LATEST_TYPED_DATE)
    end

    def ensure_dates!(req)
      typed = req.params.values_at(*DATE_FIELDS).reject { |date| safe_utf8(date).strip.empty? }
      req.halt 422, "Enter dates between 2000 and 2099" unless typed.all? { |date| valid_iso_date(date) }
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
