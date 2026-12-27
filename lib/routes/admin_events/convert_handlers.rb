# frozen_string_literal: true

require_relative "../../dedup/deduper"
require_relative "../../field_lookup"
require_relative "../../term_calendar"
require_relative "../../validation_constants"

module SchoolBell
  # Turns an event that is really a weekly routine into one, and skips the event.
  module AdminEventsConvertHandlers
    private

    def handle_convert_to_routine(req, notice)
      refuse_linked_convert!(req, notice)
      day_code = weekday_code_for(notice[:start_date])
      req.halt 422, "Event needs a weekday start date to convert to a routine" unless day_code

      routine = {
        title: notice[:title], year_groups: Array(notice[:year_groups]), days_of_week: [day_code],
        start_date: notice[:start_date], end_date: routine_end_date(notice), source: "extracted",
        source_quote: notice[:source_quote], confidence: notice[:confidence],
        newsletter_sha256: notice[:newsletter_sha256],
        newsletter_sha256s: Array(notice[:newsletter_sha256s]), needs_review: false
      }
      saved = save_converted_routine(req, routine, day_code)
      if saved[:status] == "skipped"
        deps[:repo].update_routine_sync(saved[:fingerprint], status: restored_routine_status(saved))
      end
      skip_converted_notice(req, notice)
      render_notice_list_or_redirect(req, redirect_to: "/routines", changed: [notice])
    end

    def refuse_linked_convert!(req, notice)
      if calendar_linked?(notice)
        req.halt 422, "Remove this event from Google Calendar before converting it to a routine"
      end
      return unless FieldLookup.reminder?(notice)

      req.halt 422, "Remove this event's reminder from Google Calendar before converting it to a routine"
    end

    # A routine saved earlier keeps its own dates, and any days a parent typed. If
    # they leave this event out, skipping it would lose its day, so nothing is saved.
    # Its days may be newer than this event, so they stay too until its term is over.
    def save_converted_routine(req, routine, day_code)
      fingerprint = Dedup::Deduper.routine_fingerprint(routine)
      saved = deps[:repo].upsert_routine(fingerprint, routine, keep_days: true) do |merged|
        merged[:days_of_week].include?(day_code) && Dedup::Deduper.running_on?(merged, routine[:start_date])
      end
      return saved if saved

      req.halt 422, "The saved routine doesn't include this date. Change its days or dates on the Routines page first"
    end

    # The event's last day if it runs for weeks, otherwise when its term ends.
    def routine_end_date(notice)
      start_date, end_date = notice.values_at(:start_date, :end_date).map { |date| TermCalendar.parse_iso_date(date) }
      return end_date.iso8601 if end_date && end_date >= start_date + 7

      TermCalendar.term_end(notice[:start_date])
    end

    # Second convert write (#67): the routine is already saved, so a vanished
    # notice is a logged 404 (retry-safe) while transient errors still 500.
    def skip_converted_notice(req, notice)
      deps[:repo].update_notice_sync(notice[:fingerprint], status: "skipped")
    rescue Store::NotFoundError => e
      deps[:logger].warn(
        event: "convert_to_routine_notice_not_found",
        message: e.message,
        error_class: e.class.name,
        fingerprint: notice[:fingerprint],
        routine_saved: true
      )
      req.halt 404, "Notice not found"
    end

    def weekday_code_for(date_str)
      date = TermCalendar.parse_iso_date(date_str)
      ValidationConstants::WDAY_TO_WEEKDAY[date&.wday]
    rescue TypeError
      nil
    end
  end
end
