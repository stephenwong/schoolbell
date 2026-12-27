# frozen_string_literal: true

require_relative "../../validation_constants"
require_relative "../../year_groups"
require_relative "../route_params"

module SchoolBell
  # The days off that a parent types in Settings (BL-037).
  module AdminSettingsNoSchoolHandlers
    include RouteParams

    MAX_TYPED_ROWS = 40

    private

    def handle_save_no_school_dates(req)
      rows = typed_no_school_rows(req.params["no_school_dates"])
      shown = no_school_dates_in(typed_no_school_rows(req.params["shown"]))
      deps[:repo].save_no_school_dates do |settings|
        dates = no_school_dates_after_save(no_school_dates_in(rows), shown, settings.no_school_dates)
        @no_school_error = no_school_error(rows, shown, dates)
        dates unless @no_school_error
      end
      req.redirect "/settings" unless @no_school_error

      assign_settings_state
      @children = saved_children
      @no_school_shown = shown
      # A cleared row stays, because the rows are matched to `shown` by position.
      @no_school_dates = rows.reject.with_index { |row, index| index >= shown.size && blank_no_school_row?(row) }
      response.status = 422
      view("admin/settings")
    end

    def typed_no_school_rows(raw)
      return [] unless raw.is_a?(Array)

      raw.grep(Hash).first(MAX_TYPED_ROWS).map do |row|
        { start_date: safe_utf8(row["start_date"]).strip, end_date: safe_utf8(row["end_date"]).strip,
          label: empty_to_nil(clean_notice_text(row["label"], ValidationConstants::MAX_NO_SCHOOL_LABEL_LENGTH)),
          year_groups: YearGroups::PRIMARY_YEAR_GROUPS & Array(row["year_groups"]).map { |year| safe_utf8(year) } }
      end
    end

    # The rows as they are saved. Clearing the first day removes a row.
    def no_school_dates_in(rows)
      rows.reject { |row| row[:start_date].empty? }.map do |row|
        row.merge(end_date: (row[:end_date] unless ["", row[:start_date]].include?(row[:end_date])))
      end
    end

    def blank_no_school_row?(row)
      row[:label].nil? && row.values_at(:start_date, :end_date, :year_groups).all?(&:empty?)
    end

    def no_school_error(rows, shown, dates)
      return too_many_dates(rows) if dates.size > ValidationConstants::MAX_NO_SCHOOL_DATES

      rows.each_with_index do |row, index|
        problem = no_school_row_problem(row, added: index >= shown.size)
        return "#{problem}#{" (#{row[:label]})" if row[:label]}." if problem
      end
      nil
    end

    # The page may show 30 or fewer, because it doesn't list the other parent's.
    def too_many_dates(rows)
      limit = ValidationConstants::MAX_NO_SCHOOL_DATES
      others = ", and the other parent has added some since you opened this page" if
        no_school_dates_in(rows).size <= limit
      "You can save up to #{limit} dates#{others}. Please remove some and try again."
    end

    def no_school_row_problem(row, added:)
      if row[:start_date].empty?
        return added && !blank_no_school_row?(row) ? "Choose a first day" : nil
      end

      first, last = row.values_at(:start_date, :end_date).map { |typed| valid_iso_date(typed) }
      return "Enter dates between 2000 and 2099" if first.nil? || (last.nil? && !row[:end_date].empty?)
      return unless last
      return "The last day can't be before the first day" if last < first

      days = (Date.iso8601(last) - Date.iso8601(first)).to_i + 1
      "One range can last up to #{ValidationConstants::MAX_NO_SCHOOL_DAYS} days" if
        days > ValidationConstants::MAX_NO_SCHOOL_DAYS
    end

    # As for children: this parent's changes are applied to the list as it is now.
    def no_school_dates_after_save(submitted, shown, saved)
      changed = submitted - shown
      gone = shown - submitted
      # Both parents changed the same row if it is no longer saved as this one saw it,
      # so the later save wins.
      changed_days = changed.map { |date| date[:start_date] } & (gone - saved).map { |date| date[:start_date] }
      replaced = (saved - shown).select { |date| changed_days.include?(date[:start_date]) }
      (saved - gone - replaced) | changed
    end
  end
end
