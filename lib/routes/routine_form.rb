# frozen_string_literal: true

require "date"
require_relative "../term_calendar"
require_relative "route_params"

module SchoolBell
  # Reads and checks the routine form, for the real pages and the demo.
  module RoutineForm
    include RouteParams

    private

    def routine_from_form(req)
      with_term_dates(checked_routine_params(req))
    end

    def routine_edits(req, routine)
      with_term_dates(only_changed(checked_routine_params(req), req.params["changed"]), saved: routine)
    end

    # The dates in `edits` that come from the term and not from the parent, who may
    # have left one of the two blank. Changing the label chooses its dates too.
    def dates_filled_in(req, edits)
      typed = only_changed(edits, req.params["changed"])
      typed.key?("effective_label") ? [] : (edits.keys - typed.keys) | dates_left_blank(req, typed)
    end

    def dates_left_blank(req, typed)
      filled = typed.slice("start_date", "end_date").reject { |_, date| date.to_s.empty? }
      filled.keys.select { |field| req.params[field].to_s.strip.empty? }
    end

    def checked_routine_params(req)
      attrs = sanitize_routine_params(req.params)
      ensure_title!(req, attrs)
      req.halt 422, "Select at least one weekday for the routine" if attrs["days_of_week"].empty?
      ensure_dates!(req)
      ensure_ends_after_start!(req)
      ensure_evening_time!(req, attrs)
      attrs
    end

    # A blank time means the usual one, and the box wins over any time.
    def ensure_evening_time!(req, attrs)
      typed = safe_utf8(req.params["evening_time"]).strip
      return if typed.empty? || [typed, ValidationConstants::NO_EVENING_REMINDER].include?(attrs["evening_time"])

      req.halt 422, "The evening reminder must be between noon and 11:59 PM"
    end

    # Without its end, the routine would repeat for ever.
    def ensure_ends_after_start!(req)
      start_date, end_date = req.params.values_at("start_date", "end_date").map { |typed| valid_iso_date(typed) }
      req.halt 422, "The end date must be on or after the start date" if start_date && end_date && end_date < start_date
    end

    # A label that names a term gives a routine any date it lacks. Both dates move
    # if only the label was changed and the saved ones belong to another term. A
    # saved start without an end belongs to the term it is in.
    def with_term_dates(attrs, saved: {})
      label = attrs.fetch("effective_label") { saved[:effective_label] }
      typed = attrs.key?("start_date")
      dates = (typed ? attrs.values_at("start_date", "end_date") : saved.values_at(:start_date, :end_date))
              .map { |date| TermCalendar.parse_iso_date(date)&.iso8601 }
      relabelled = attrs.key?("effective_label") && !typed
      moved = relabelled && !fill_from_term(label, dates.first, dates.last || TermCalendar.term_end(dates.first))
      filled = fill_from_term(label, *(moved ? [nil, nil] : dates)) || dates
      filled == dates ? attrs : attrs.merge("start_date" => filled.first, "end_date" => filled.last)
    end

    # Nil when the dates belong to another term than the one in the label.
    def fill_from_term(label, start_date, end_date)
      on_date = TermCalendar.parse_iso_date(start_date || end_date) || Date.today
      term = TermCalendar.resolve_term_dates(effective_label: label, on: on_date)
      return [start_date, end_date] unless term&.fetch(:start_date)

      first, last = term.values_at(:start_date, :end_date)
      # A start after the weeks in the label can still be in their term.
      last = TermCalendar.term_end(last) if end_date.nil? && start_date.to_s > last
      return if start_date.to_s > last || (end_date && end_date < first)

      [start_date || first, end_date || last]
    end
  end
end
