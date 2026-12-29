# frozen_string_literal: true

require "digest"
require_relative "../year_groups"
require_relative "../field_lookup"
require_relative "../routine_days"
require_relative "../text_scrub"

module SchoolBell
  module Dedup
    class Deduper
      STOP_WORDS = %w[and the of for at in to].freeze

      def self.fingerprint(event)
        data = event
        title = FieldLookup.field(data, :title).to_s.downcase.strip
        start_date = FieldLookup.field(data, :start_date).to_s.strip
        start_time = FieldLookup.field(data, :start_time).to_s.strip
        location = FieldLookup.field(data, :location).to_s.downcase.strip
        years = Array(FieldLookup.field(data, :year_groups)).map { |y| y.to_s.downcase.strip }.sort.join(",")

        canonical = [title, start_date, start_time, location, years].join("|")
        Digest::SHA256.hexdigest(canonical)
      end

      def self.routine_fingerprint(routine)
        data = routine
        title = FieldLookup.field(data, :title).to_s.strip.downcase
        year_groups = Array(FieldLookup.field(data, :year_groups))
                      .map { |yr| yr.to_s.strip }.reject(&:empty?).sort.join(",")
        days_of_week = Array(FieldLookup.field(data, :days_of_week))
                       .map { |day| day.to_s.strip.upcase }.reject(&:empty?).sort.join(",")
        Digest::SHA256.hexdigest("routine:#{title}:#{year_groups}:#{days_of_week}")
      end

      # Keeps the letters of every script. Without them, two titles in Chinese
      # would both come out empty and look the same. An emoji often ends in an
      # invisible mark, which goes with it.
      NOT_A_WORD = /[^\p{L}\p{M}\p{N}\s]\p{M}*/
      # "Fête" and "Fete" are one word, and so are "Father's" and "Fathers'".
      LATIN_ACCENTS = /(?<=\p{Latin})\p{Mn}+/
      APOSTROPHE = /(?<=\p{L})['’‘ʼ´`]/

      CALLED_OFF = /\A(?:cancel|postpon)/

      def self.words(text)
        text = TextScrub.scrub_string(text)
        text = text.unicode_normalize(:nfd).gsub(LATIN_ACCENTS, "").unicode_normalize(:nfc) unless text.ascii_only?
        text.downcase.gsub(APOSTROPHE, "").gsub(NOT_A_WORD, " ").split
      end

      def self.normalize_title(title)
        (words(title) - STOP_WORDS).join(" ")
      end

      # Shared map/reject/uniq/sort pipeline for NON-digest canonical/set
      # lists (#55), with every flag restated at each call site. The
      # fingerprint paths above are deliberately NOT routed through here:
      # their exact shapes (no reject/uniq, case handling) feed stored
      # SHA-256 digests and would silently change them.
      def self.normalized_list(values, transform:, sort: false, reject: false, uniq: false)
        list = Array(values).map { |value| transform.call(value) }
        list = list.reject(&:empty?) if reject
        list = list.uniq if uniq
        list = list.sort if sort
        list
      end

      # Canonical identity for routine matching only. Never feeds
      # routine_fingerprint (stored document identity): case/duplicate
      # variants map to this key, which is then merged to the stored fingerprint.
      def self.routine_canonical_key(routine)
        title = normalize_title(FieldLookup.field(routine, :title))
        years = named_years(routine)
        days = normalized_list(FieldLookup.field(routine, :days_of_week),
                               transform: ->(day) { day.to_s.strip.upcase },
                               reject: true, uniq: true, sort: true)
        [title, years.join(","), days.join(",")]
      end

      # Shared conflict predicate for canonical/token/deterministic merges.
      # True when both start_times are present and unequal, or both items name
      # years and have none in common. A range such as "Years 3-6" counts as each
      # of its years. An item for every child fits any years (named_years).
      def self.conflicting?(item_a, item_b)
        time_conflict?(item_a, item_b) || year_conflict?(item_a, item_b)
      end

      def self.time_conflict?(item_a, item_b)
        time_a = FieldLookup.non_empty_str(item_a, :start_time)
        time_b = FieldLookup.non_empty_str(item_b, :start_time)
        !time_a.nil? && !time_b.nil? && time_a != time_b
      end

      def self.year_conflict?(item_a, item_b)
        years_a = named_years(item_a)
        years_b = named_years(item_b)
        years_a.any? && years_b.any? && !years_a.intersect?(years_b)
      end

      # Also true when only one of the two is for every child.
      def self.other_children?(item_a, item_b)
        year_conflict?(item_a, item_b) || for_every_child?(item_a) != for_every_child?(item_b)
      end

      def self.for_every_child?(item)
        named_years(item).empty?
      end

      # None when it's for every child.
      def self.named_years(item)
        years = normalized_year_set(item)
        YearGroups.every_year?(years) ? [] : years.sort
      end

      def self.normalized_year_set(item)
        normalized_list(years_in(item), transform: :downcase.to_proc, reject: true, uniq: true, sort: false)
      end

      def self.years_in(item)
        Array(FieldLookup.field(item, :year_groups)).flat_map { |label| YearGroups.years_in(label) }
      end

      # "Swimming Carnival Cancelled" is news about the saved carnival. A merge
      # would keep only the old title, so nobody would see it.
      def self.called_off?(item, saved)
        words, saved_words = [item, saved].map { |event| words(FieldLookup.field(event, :title)) }
        (words - saved_words).any?(CALLED_OFF)
      end

      # A merge keeps the saved dates, so an event that has moved must not be
      # merged. A day within a longer saved event hasn't moved.
      def self.moved?(item, saved)
        start, finish = date_range(item)
        saved_start, saved_finish = date_range(saved)
        return false if start.nil? || saved_start.nil? || start == saved_start

        start < saved_start || finish > saved_finish || finish > start
      end

      def self.date_range(item)
        start = FieldLookup.non_empty_str(item, :start_date)
        [start, FieldLookup.non_empty_str(item, :end_date) || start]
      end

      # A routine that has ended, or hasn't started, can't explain an event. Nor can a
      # fortnightly or monthly one that isn't on that day. The weekday of a weekly one
      # doesn't matter here, because the AI may match it anyway (ADR-029).
      def self.running_on?(routine, date)
        return true if date.to_s.empty?

        start, finish = %i[start_date end_date].map { |field| FieldLookup.non_empty_str(routine, field) }
        return false unless (start.nil? || start <= date) && (finish.nil? || date <= finish)

        days = RoutineDays.new(routine)
        day = TermCalendar.parse_iso_date(date) unless days.weekly?
        days.weekly? || (!day.nil? && days.on?(day))
      end

      def self.canonical_key(event)
        data = event
        [
          normalize_title(FieldLookup.field(data, :title)),
          FieldLookup.field(data, :start_date).to_s.strip
        ]
      end
    end
  end
end
