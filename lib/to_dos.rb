# frozen_string_literal: true

require "date"
require_relative "field_lookup"
require_relative "term_calendar"

module SchoolBell
  # The one rule for what a parent has to do (BL-003). Each method takes a saved
  # event with symbol keys and reads nothing else.
  module ToDos
    # How long an unticked to-do stays listed after its due date.
    OVERDUE_DAYS = 14
    # A reminder alerts at this hour on the day before it.
    ALERT_HOUR = 21
    OPEN_STATES = %i[open overdue].freeze

    module_function

    def to_do?(record)
      action = record[:action_required]
      (!!action && !action.to_s.strip.empty?) || !blank?(record[:deadline])
    end

    def due_date(record)
      value = blank?(record[:deadline]) ? record[:start_date] : record[:deadline]
      TermCalendar.parse_iso_date(value.to_s.strip) unless blank?(value)
    end

    # The parent's words, or else the newsletter's. Nil for a bare tick.
    def wording(record)
      [record[:own_action], record[:action_required]].find { |text| text.is_a?(String) && !text.strip.empty? }
    end

    # :open, :overdue, :done, or :none when it isn't listed.
    def state(record, today: Date.today)
      return :none unless to_do?(record) && !%w[skipped merged].include?(record[:status].to_s)

      due = due_date(record)
      return :none if due && (today - due).to_i > OVERDUE_DAYS
      return :done unless blank?(record[:to_do_done_at])

      due && due < today ? :overdue : :open
    end

    def open?(record, today: Date.today)
      OPEN_STATES.include?(state(record, today: today))
    end

    # What a saved reminder was given, kept to notice when it goes out of date.
    def reminder_text(record)
      "#{record[:title]}\n#{wording(record)}"
    end

    # Which reminder button a card offers: :add, or for a saved reminder
    # :new_date and :new_details (update or remove), :set and :stale (remove).
    def reminder(record, now: Time.now)
      open = open?(record, today: now.to_date)
      due = due_date(record)
      if FieldLookup.reminder?(record)
        saved_reminder(record, open ? due : nil, now.to_date)
      elsif open && due && !alert_passed?(record, now: now)
        :add
      end
    end

    def alert_passed?(record, now: Time.now)
      due = due_date(record)
      return false unless due

      night = due - 1
      now >= Time.new(night.year, night.month, night.day, ALERT_HOUR)
    end

    def saved_reminder(record, due, today)
      return :stale unless due && due >= today
      return :new_date if record[:reminder_date].to_s != due.iso8601

      record[:reminder_text].to_s == reminder_text(record) ? :set : :new_details
    end

    def blank?(value)
      value.to_s.strip.empty?
    end
  end
end
