# frozen_string_literal: true

require "date"

module SchoolBell
  module Evals
    # One dated thing in a newsletter, as the answer key has it.
    class KeyItem
      KINDS = %w[must either clutter].freeze
      FIELDS = %w[title also kind date time end due place or note bring].freeze
      OTHER_FIELDS = %w[date time end].freeze
      # Words that say nothing about which event a title means.
      SMALL_WORDS = %w[a an and at before by due for from in of on our s school the to with].freeze

      # Words that many places share, so a place without them is still the same one.
      PLACE_WORDS = %w[church hall room st].freeze

      attr_reader :title, :kind, :date, :due, :last_day, :place, :bring

      def initialize(entry)
        check!(entry)
        @title = entry["title"]
        @kind = entry["kind"]
        @date = entry["date"]
        @due = entry["due"]
        @last_day = entry["end"]
        @times = Array(entry["time"])
        @others = Array(entry["or"])
        @titles = [@title, *entry["also"]].map { |title| words(title) }
        @place = entry["place"]
        @bring = Array(entry["bring"]).map(&:to_s) if entry["bring"]
        @place_words = words(@place)
      end

      def must? = kind == "must"

      # Its main date, whatever the time, or another accepted one with its own time.
      def on?(date, time)
        date == @date || @others.any? { |other| other["date"] == date && other["time"] == time }
      end

      def covers?(date) = !last_day.nil? && date.between?(@date, last_day)

      def time_ok?(date, time)
        return true if @others.any? { |other| other["date"] == date && other["time"] == time }

        @times.empty? ? time.nil? : @times.include?(time)
      end

      # Nil is right for an event that lasts one day.
      def last_day_ok?(day)
        day == last_day || @others.any? { |other| other["end"] && other["end"] == day }
      end

      def dates
        [@date, @due, *@others.flat_map { |other| other.values_at("date", "end") },
         *(Date.iso8601(@date)..Date.iso8601(last_day || @date)).map(&:iso8601)].compact
      end

      # From 0 to 1: how many words the title shares with one of this item's titles.
      # Words that only name the place don't count against it.
      def title_fit(title)
        given = words(title)
        @titles.map { |own| shared(own, given - (@place_words - own)) }.max
      end

      # Whether the event's own location is somewhere else.
      def wrong_place?(event)
        return false if place.nil? || event.location.nil?

        given = words(event.location)
        return false if (given - PLACE_WORDS).empty?

        own = @place_words - PLACE_WORDS
        !(own.empty? ? @place_words : own).intersect?(given)
      end

      # Whether an entry for something else on the same day names this too, such as
      # "Presentation and Last Day of School".
      def named_in?(event)
        return false unless on?(event.date, event.time) && (@times.empty? || time_ok?(event.date, event.time))
        return false unless @place_words.empty? || place_fit(event) >= 1

        @titles.any? { |own| own.any? && (own - words(event.title)).empty? }
      end

      # How much of the place the event names, in its location or its title.
      def place_fit(event)
        return 0 if @place_words.empty?

        (@place_words & (words(event.location) | words(event.title))).size.fdiv(@place_words.size)
      end

      private

      def shared(own, given)
        return 0 if own.empty? || given.empty?

        common = (own & given).size
        # Half for each side, so that a longer title still fits, but less well.
        (common.fdiv(own.size) + common.fdiv(given.size)) / 2
      end

      def words(text)
        text.to_s.downcase.gsub(/['’]/, "").scan(/[[:alnum:]]+/).map do |word|
          word.delete_suffix("s")
        end.uniq - SMALL_WORDS
      end

      def check!(entry)
        unknown = entry.keys - FIELDS + Array(entry["or"]).flat_map { |other| other.keys - OTHER_FIELDS }
        problem = if unknown.any? then "unknown field #{unknown.first}"
                  elsif entry["title"].to_s.strip.empty? then "no title"
                  elsif !KINDS.include?(entry["kind"]) then "kind must be one of #{KINDS.join(", ")}"
                  elsif entry["date"].nil? then "no date"
                  else bad_value([entry, *entry["or"]])
                  end
        raise ArgumentError, "Answer key, #{entry["title"].inspect}: #{problem}" if problem
      end

      def bad_value(parts)
        dates = parts.flat_map { |part| part.values_at("date", "end", "due") }.compact
        times = parts.flat_map { |part| Array(part["time"]) }
        bad = dates.find { |date| !date?(date) } || times.find do |time|
          !time.to_s.match?(/\A([01]\d|2[0-3]):[0-5]\d\z/)
        end
        "#{bad.inspect} isn't a date or time in quotes" if bad
      end

      def date?(value)
        value.is_a?(String) && value.match?(/\A\d{4}-\d\d-\d\d\z/) && Date.valid_date?(*value.split("-").map(&:to_i))
      end
    end
  end
end
