# frozen_string_literal: true

require "date"
require_relative "field_lookup"
require_relative "term_calendar"
require_relative "to_dos"
require_relative "year_groups"

module SchoolBell
  module ItemCounts
    EVENT_STATUSES = %w[pending approved skipped].freeze
    ROUTINE_STATUSES = %w[pending synced skipped].freeze

    module_function

    def notice_past?(notice, today: Date.today)
      record = YearGroups.symbolize_keys(notice)
      end_str = record[:end_date].to_s.strip
      start_str = record[:start_date].to_s.strip
      effective = end_str.empty? ? start_str : end_str
      return false if effective.empty?

      date = TermCalendar.parse_iso_date(effective)
      return false unless date

      date < today
    end

    def notice_action_required?(notice)
      value = YearGroups.symbolize_keys(notice)[:action_required]
      value ? !value.to_s.strip.empty? : false
    end

    def filter_by_year_groups(items, default_year_groups: [], show_all: false)
      partition_by_year_groups(items, default_year_groups: default_year_groups, show_all: show_all).first
    end

    def partition_by_year_groups(items, default_year_groups: [], show_all: false)
      list = Array(items)
      selected = normalized_selected_years(default_year_groups, show_all: show_all)
      return [list, []] if selected.empty?

      list.partition do |item|
        record = YearGroups.symbolize_keys(item)
        YearGroups.matches_selected_year_groups?(record[:year_groups], selected)
      end
    end

    # True when a family has chosen year groups and this item is for others.
    def other_years?(record, default_year_groups)
      selected = normalized_selected_years(default_year_groups)
      !matches_selected?(YearGroups.symbolize_keys(record), selected)
    end

    # BL-043: the hidden items that "hidden by your filters" counts, from
    # [record, word] pairs. Past events and other year groups don't count.
    def countable_hidden_notices(pairs, default_year_groups: [], today: Date.today)
      Array(pairs).reject do |notice, _word|
        notice[:status].to_s == "merged" || notice_past?(notice, today: today) ||
          other_years?(notice, default_year_groups)
      end
    end

    def countable_hidden_routines(pairs, default_year_groups: [])
      Array(pairs).reject { |routine, _word| other_years?(routine, default_year_groups) }
    end

    def notice_tab_counts(notices, today: Date.today, default_year_groups: [], show_all: false)
      counts = {
        upcoming: 0, pending: 0, approved: 0, skipped: 0, past: 0,
        todo: 0, todo_done: 0, review_count: 0, active_count: 0, clearable: 0, skippable: 0
      }
      scoped = filter_by_year_groups(notices, default_year_groups: default_year_groups, show_all: show_all)
      scoped.each { |notice| tally_notice_tab!(counts, YearGroups.symbolize_keys(notice), today: today) }
      counts
    end

    def routine_tab_counts(routines, default_year_groups: [], show_all: false)
      counts = { active: 0, pending: 0, synced: 0, skipped: 0 }
      scoped = filter_by_year_groups(routines, default_year_groups: default_year_groups, show_all: show_all)
      scoped.each { |routine| tally_routine_tab!(counts, YearGroups.symbolize_keys(routine)) }
      counts
    end

    def newsletter_yield(notices, routines, today: Date.today, default_year_groups: [], show_all: false)
      selected = normalized_selected_years(default_year_groups, show_all: show_all)
      yield_by_sha = {}
      Array(notices).each { |n| add_notice_to_yield!(yield_by_sha, n, selected: selected, today: today) }
      Array(routines).each { |r| add_routine_to_yield!(yield_by_sha, r, selected: selected) }
      yield_by_sha.delete(nil)
      yield_by_sha.delete("")
      yield_by_sha
    end

    def normalized_selected_years(default_year_groups, show_all: false)
      return [] if show_all

      Array(default_year_groups).map { |y| y.to_s.strip.downcase }.reject(&:empty?)
    end

    def matches_selected?(record, selected)
      return true if selected.empty?

      YearGroups.matches_selected_year_groups?(record[:year_groups], selected)
    end

    def tally_notice_tab!(counts, record, today:)
      return if record[:status].to_s == "merged"

      tally_to_do!(counts, record, today: today)
      if notice_past?(record, today: today)
        counts[:past] += 1
        return
      end

      status = record[:status].to_s
      tally_upcoming_meta!(counts, record) unless status == "skipped"
      counts[status.to_sym] += 1 if EVENT_STATUSES.include?(status)
      # Skip remaining and Clear skipped pass over an event with a reminder, and
      # Clear skipped keeps the ones that are still in Google Calendar.
      return if FieldLookup.reminder?(record)

      counts[:skippable] += 1 if status == "pending"
      counts[:clearable] += 1 if status == "skipped" && !FieldLookup.calendar_linked?(record)
    end

    def tally_upcoming_meta!(counts, record)
      counts[:upcoming] += 1
      counts[:active_count] += 1
      counts[:review_count] += 1 if record[:needs_review]
    end

    # To-dos repeat events on the other tabs, and can be past ones.
    def tally_to_do!(counts, record, today:)
      state = ToDos.state(record, today: today)
      counts[:todo] += 1 if ToDos::OPEN_STATES.include?(state)
      counts[:todo_done] += 1 if state == :done
    end

    def tally_routine_tab!(counts, record)
      status = record[:status].to_s
      status = "pending" if status.empty?
      counts[:active] += 1 unless status == "skipped"
      counts[status.to_sym] += 1 if ROUTINE_STATUSES.include?(status)
    end

    def empty_newsletter_yield
      {
        events: { total: 0, pending: 0, approved: 0, skipped: 0, past: 0, other_years: 0 },
        routines: { total: 0, pending: 0, synced: 0, skipped: 0, other_years: 0 }
      }
    end

    def add_notice_to_yield!(yield_by_sha, notice, selected:, today:)
      record = YearGroups.symbolize_keys(notice)
      return if record[:status].to_s == "merged"

      entry = (yield_by_sha[record[:newsletter_sha256]] ||= empty_newsletter_yield)
      return entry[:events][:other_years] += 1 unless matches_selected?(record, selected)

      entry[:events][:total] += 1
      return entry[:events][:past] += 1 if notice_past?(record, today: today)

      tally_status!(entry[:events], record[:status].to_s, allowed: EVENT_STATUSES)
    end

    def add_routine_to_yield!(yield_by_sha, routine, selected:)
      record = YearGroups.symbolize_keys(routine)
      sha = record[:newsletter_sha256]
      return if sha.to_s.empty?

      entry = (yield_by_sha[sha] ||= empty_newsletter_yield)
      return entry[:routines][:other_years] += 1 unless matches_selected?(record, selected)

      entry[:routines][:total] += 1
      tally_status!(entry[:routines], record[:status].to_s, allowed: ROUTINE_STATUSES, default: "pending")
    end

    def tally_status!(bucket, status, allowed:, default: nil)
      status = default if default && status.empty?
      bucket[status.to_sym] += 1 if allowed.include?(status)
    end

    class << self
      private :normalized_selected_years, :matches_selected?, :tally_notice_tab!,
              :tally_upcoming_meta!, :tally_routine_tab!, :empty_newsletter_yield,
              :add_notice_to_yield!, :add_routine_to_yield!, :tally_status!
    end
  end
end
