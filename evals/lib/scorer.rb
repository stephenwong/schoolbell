# frozen_string_literal: true

require_relative "../../lib/year_groups"
require_relative "key_item"
require_relative "note_scoring"

module SchoolBell
  module Evals
    # Compares what a model found in one newsletter with the answer key. Plain rules,
    # so that the same answer always gets the same score.
    class Scorer
      include NoteScoring

      # Two titles this alike can mean the same event.
      SAME_TITLE = 0.5

      # One event in the model's answer. Models often repeat the day as the last day.
      class Event
        attr_reader :title, :date, :time, :last_day, :due, :location, :notes, :idea

        def initialize(fields)
          @title, @date, @time, @due, @location, @notes, @idea =
            fields.values_at("title", "start_date", "start_time", "deadline", "location", "prep_notes", "prep_idea")
          @last_day = fields["end_date"] unless fields["end_date"] == @date
        end

        def to_s = [date, time, title].compact.join(" ")
      end

      def initialize(key)
        @items = key["events"].map { |entry| KeyItem.new(entry) }
        @routines = Array(key["routines"])
      end

      # Each kind of mistake, with a line that names every one. Misses and wrong times
      # are only for must-have events, and count once for each.
      def score(answer)
        @lines = { wrong_dates: [], repeated: [], clutter: [], wrong_places: [] }
        @pairs = {}
        @misplaced = []
        @late = {}
        events = Array(answer["events"]).map { |fields| Event.new(fields) }
        pair_same_day(events)
        @pairs.each { |item, event| check_pair(item, event) }
        @repeats = Hash.new { |repeats, item| repeats[item] = [] }
        (events - @pairs.values).each { |event| place_leftover(event) }
        check_last_days
        { **@lines, missed: missed, wrong_times: @late.values, routines: routine_differences(answer),
                    **score_notes(events), events: events.size }
      end

      # A failed read misses every must-have event. Nothing else about it can be scored.
      def score_failure
        musts = @items.select(&:must?)
        { missed: lines_for(musts), missed_notes: lines_for(musts.select(&:bring)) }
      end

      private

      def pair_same_day(events)
        options = events.product(@items).filter_map do |event, item|
          fit = day_fit(event, item) if item.on?(event.date, event.time)
          [fit, event, item] if fit
        end
        options.sort_by.with_index { |(fit, _event, _item), index| [-fit, index] }.each do |_fit, event, item|
          @pairs[item] = event unless @pairs.key?(item) || @pairs.value?(event)
        end
      end

      # Title, time and place together, because services at two churches can share a
      # title and a time. Nil when they don't look like the same event, or when the
      # title is exactly that of an event on another day.
      def day_fit(event, item)
        title = item.title_fit(event.title)
        on_time = event.time && item.time_ok?(event.date, event.time)
        return nil unless title >= SAME_TITLE || (on_time && item.place_fit(event) >= SAME_TITLE)
        return nil if title < 1 && title >= SAME_TITLE && best_item(event).title_fit(event.title) >= 1

        title + item.place_fit(event) + (on_time ? 1 : 0)
      end

      # The item whose title fits best. Of those that fit equally well, one on the same
      # day comes first, then one at the same time.
      def best_item(event)
        fitting = @items.select { |item| item.title_fit(event.title) >= SAME_TITLE }
        fitting.max_by do |item|
          same_day = item.on?(event.date, event.time) || item.covers?(event.date)
          [item.title_fit(event.title), same_day ? 1 : 0, item.time_ok?(event.date, event.time) ? 1 : 0,
           item.place_fit(event)]
        end
      end

      def check_pair(item, event)
        add(:clutter, event, "marked as clutter") if item.kind == "clutter"
        late(item, event, "wrong time") unless item.time_ok?(event.date, event.time)
        add(:wrong_places, event, "at #{event.location}, but the key has #{item.place}") if item.wrong_place?(event)
        check_other_dates(item, event)
      end

      def place_leftover(event)
        item = best_item(event)
        return place_stranger(event) unless item

        if item.on?(event.date, event.time) || (item.covers?(event.date) && @pairs.key?(item))
          repeat(item, event)
        else
          @misplaced << item
          add(:wrong_dates, event, "the key has #{item.title} on #{item.date}")
        end
      end

      def place_stranger(event)
        if @items.any? { |item| item.dates.include?(event.date) }
          add(:clutter, event, "not in the key")
        else
          add(:wrong_dates, event, "the key has nothing on that day")
        end
      end

      def repeat(item, event)
        @repeats[item] << event
        add(:repeated, event, "same as #{item.title}")
        on_first_day = item.on?(event.date, event.time)
        late(item, event, "wrong time") if event.time && on_first_day && !item.time_ok?(event.date, event.time)
        check_other_dates(item, event)
      end

      def check_other_dates(item, event)
        if event.last_day && !item.last_day_ok?(event.last_day)
          add(:wrong_dates, event, "ends #{event.last_day}, but the key has #{item.last_day || "one day"}")
        end
        return if event.due.nil? || event.due == item.due || (item.due.nil? && event.due == event.date)

        add(:wrong_dates, event, "due #{event.due}, but the key has #{item.due || "no due date"}")
      end

      # One entry for each day says when an event ends too.
      def check_last_days
        @pairs.each do |item, event|
          next if item.last_day.nil? || event.last_day
          next if @repeats[item].any? { |other| [other.date, other.last_day].include?(item.last_day) }

          late(item, event, "no last day")
        end
      end

      def missed
        unpaired = @items.select(&:must?) - @pairs.keys - @misplaced
        lines_for(unpaired.reject { |item| @pairs.each_value.any? { |event| item.named_in?(event) } })
      end

      def lines_for(items) = items.map { |item| "#{item.date} #{item.title}" }

      def late(item, event, problem)
        @late[item] ||= "#{event}: #{problem}" if item.must?
      end

      def add(kind, event, reason)
        @lines[kind] << "#{event}: #{reason}"
      end

      # One line for each year and day, because a model can group them in many right ways.
      def routine_differences(answer)
        wanted = @routines.flat_map { |routine| each_day(routine["title"], routine["years"], routine["days"]) }.to_h
        found = Array(answer["routines"]).flat_map do |routine|
          each_day(*routine.values_at("title", "year_groups", "days_of_week"))
        end.to_h
        { "Missing" => [wanted, found], "Extra" => [found, wanted] }.flat_map do |word, (these, those)|
          (these.keys - those.keys).map { |year, day| "#{word}: #{year} on #{day} (#{these[[year, day]]})" }
        end
      end

      # {[year, day] => title}
      def each_day(title, years, days)
        years = Array(years).map { |year| YearGroups.normalize_year_group(year) }
        years.product(Array(days)).to_h { |slot| [slot, title] }.to_a
      end
    end
  end
end
