# frozen_string_literal: true

require "digest"
require_relative "../year_groups"
require_relative "field_lookup"

module SchoolBell
  module Calendar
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

      def self.normalize_title(title)
        title.to_s
             .downcase
             .gsub(/[\u2010-\u2015\u2212\u2018\u2019\u201C\u201D]/, " ")
             .gsub(/[^a-z0-9\s]/, " ")
             .split
             .reject { |word| STOP_WORDS.include?(word) }
             .join(" ")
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
        years = normalized_list(FieldLookup.field(routine, :year_groups),
                                transform: ->(y) { YearGroups.normalize_year_group(y) },
                                reject: true, uniq: true, sort: true)
        days = normalized_list(FieldLookup.field(routine, :days_of_week),
                               transform: ->(day) { day.to_s.strip.upcase },
                               reject: true, uniq: true, sort: true)
        [title, years.join(","), days.join(",")]
      end

      # Shared conflict predicate for canonical/token/deterministic merges.
      # True when both start_times are present and unequal, or both year
      # sets are non-empty/non-whole-school and disjoint after
      # YearGroups.normalize_year_group + downcase. Whole-school (any
      # YearGroups.whole_school_label?) is a superset wildcard on either side.
      def self.conflicting?(item_a, item_b)
        time_conflict?(item_a, item_b) || year_conflict?(item_a, item_b)
      end

      def self.time_conflict?(item_a, item_b)
        time_a = FieldLookup.non_empty_str(item_a, :start_time)
        time_b = FieldLookup.non_empty_str(item_b, :start_time)
        !time_a.nil? && !time_b.nil? && time_a != time_b
      end

      def self.year_conflict?(item_a, item_b)
        years_a = normalized_year_set(item_a)
        years_b = normalized_year_set(item_b)
        return false if years_a.empty? || years_b.empty?
        return false if whole_school_years?(years_a) || whole_school_years?(years_b)

        !years_a.intersect?(years_b)
      end

      def self.normalized_year_set(item)
        normalized_list(FieldLookup.field(item, :year_groups),
                        transform: ->(y) { YearGroups.normalize_year_group(y).to_s.strip.downcase },
                        reject: true, uniq: true, sort: false)
      end

      def self.whole_school_years?(normalized_years)
        Array(normalized_years).any? { |y| YearGroups.whole_school_label?(y) }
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
