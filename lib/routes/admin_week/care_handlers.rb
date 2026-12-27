# frozen_string_literal: true

require_relative "../calendar_sync_action"
require_relative "../guide_responses"

module SchoolBell
  # The buttons that put a reminder to arrange care in Google Calendar, and take it
  # out (BL-037). Plain forms, like Mark done, so the page needs no script. The day,
  # its reason and the names are worked out again here, not taken from the form.
  module AdminWeekCareHandlers
    include CalendarSyncAction
    include GuideResponses

    DAY_CHANGED = "This day has changed. Check it and try again."

    private

    def handle_care(req)
      req.post("care_reminder") { add_care_reminder(req, req.params["date"].to_s) }
      req.post("care_reminder_remove") { remove_care_reminder(req, req.params["date"].to_s) }
      # A refused one leaves its address in the address bar.
      req.get(%w[care_reminder care_reminder_remove]) { req.redirect AdminEventsReminderHandlers::WEEK_PAGE }
    end

    def add_care_reminder(req, date)
      return show_care(req, date) if family_settings.care_reminders.key?(date)

      load_week
      day_off = @week.days_off.care_for(date)
      return refuse_care unless day_off

      care = { date: date, title: day_off.care_title, remind_on: day_off.remind_on.iso8601 }
      finish_care(req, date) do |calendar|
        added = calendar.add_care_reminder(care)
        deps[:repo].save_care_reminder(date, event_id: added[:cal_event_id], remind_on: care[:remind_on])
        @calendar_saved = true
      end
    end

    # The saved link goes only once Google has confirmed.
    def remove_care_reminder(req, date)
      saved = family_settings.care_reminders[date]
      unless saved
        load_week
        return refuse_care
      end

      finish_care(req, date) do |calendar|
        calendar.remove_reminder(saved[:event_id])
        deps[:repo].clear_care_reminder(date, saved)
      end
    end

    def finish_care(req, date)
      @care_error = with_calendar_sync({}) do |calendar|
        yield calendar
        nil
      end
      unless @care_error
        guide_update(AdminEventsReminderHandlers::WEEK_PAGE)
        return show_care(req, date)
      end

      load_week unless @week
      view("admin/week")
    end

    def refuse_care
      response.status = 422
      @care_error = { sync_error: DAY_CHANGED }
      view("admin/week")
    end

    def show_care(req, date) = req.redirect("#{AdminEventsReminderHandlers::WEEK_PAGE}?care=#{date}")

    # What the last button did, from the day in the address and what is saved now.
    def care_message(date)
      return unless TermCalendar.parse_iso_date(date)

      saved = family_settings.care_reminders[date]
      return "Reminder removed." unless saved

      "Reminder set for #{week_short_date(Date.iso8601(saved[:remind_on]))} at " \
        "#{format_clock_time(DaysOff::CARE_TIME)}."
    end
  end
end
