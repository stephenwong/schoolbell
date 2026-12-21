# frozen_string_literal: true

require "digest"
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
