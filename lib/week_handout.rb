# frozen_string_literal: true

require_relative "prep_details"
require_relative "view_helpers"
require_relative "week_plan"

module SchoolBell
  # What may leave This week (BL-036), for the printout and the text to copy. Both
  # read it from here, so nothing else on the page can reach them.
  class WeekHandout
    include ViewHelpers

    NOTHING_ON = "Nothing on"
    # With or without "https://", but not the end of an email address, or a new
    # sentence after a missing space ("Hall.Bring a hat"). Without it, an ending
    # that isn't listed needs a path ("qkr.app/x").
    LINK_END = /[^\s.,;:!?)\]]/
    LINK = %r{
      (?:https?://|www\.)\S*#{LINK_END}
      |(?<![@\w.-])(?:[a-z0-9-]+\.)+(?!(?-i:[A-Z][a-z]))
       (?:(?:com|org|net|edu|gov|info|au|nz|uk|io|ly|gle)\b(?![@\w-])(?:[/?\#:]\S*#{LINK_END}|/)?
         |[a-z]{2,}/(?:\S*#{LINK_END})?)
    }xi
    LINK_NOTE = "(link not shown)"

    Item = Data.define(:title, :who, :facts, :notes)
    Day = Data.define(:heading, :items)

    # `week` is a WeekPlan for the same day.
    def initialize(week, today:)
      @week = week
      @today = today
    end

    def title = "This week, #{TermCalendar.format_date_range(@today, @today + WeekPlan::DAYS - 1)}"

    # A day with only left-out items isn't listed, because "Nothing on" would be wrong.
    def days
      @days ||= @week.days.filter_map do |day|
        items = day.printable_rows.map { |row| item(row) }
        Day.new(heading: full_date(day.date), items: items) if items.any? || day.nothing_on?
      end
    end

    def empty_note = ("No events or routines have been added for these days." if days.empty?)

    def left_out_notes
      counts = @week.left_out_counts
      [left_out_note(counts[:to_review], "still to review"),
       left_out_note(counts[:removed], "removed from Google Calendar")].compact
    end

    def made_on = "Made on #{full_date(@today)} #{@today.year}"

    def text
      blocks = [[title], *days.map { |day| day_lines(day) }, [*empty_note], [*left_out_notes, made_on]]
      "#{blocks.reject(&:empty?).map { |block| block.join("\n") }.join("\n\n")}\n"
    end

    private

    # Not "Today" or "Tomorrow", which would soon be wrong on the fridge.
    def full_date(date) = date.strftime("%A %-d %b")

    def item(row)
      record = row.record
      event_date = week_event_date(row)
      facts = [week_row_time(row), ("Event on #{event_date}" if event_date), place(row), row.label]
      notes = [(PrepDetails.line(record) if row.kind == :event), to_do_line(row)]
      Item.new(title: tidy(record[:title]), who: row.who.join(", "),
               facts: facts.compact.map { |fact| tidy(fact) }, notes: notes.compact.map { |note| tidy(note) })
    end

    # A place that is only a link says nothing without it.
    def place(row)
      place = tidy(row.record[:location]) if row.kind == :event
      place unless ["", LINK_NOTE].include?(place)
    end

    def to_do_line(row)
      parts = week_to_do(row)
      [*parts, ("(done)" if row.to_do == :done)].compact.join(" ") if parts
    end

    def tidy(text) = text.to_s.gsub(LINK, LINK_NOTE).split.join(" ")

    def left_out_note(count, what)
      return if count.zero?

      count == 1 ? "1 item #{what} isn't shown." : "#{count} items #{what} aren't shown."
    end

    def day_lines(day)
      [day.heading, *(day.items.empty? ? [NOTHING_ON] : day.items.flat_map { |item| item_lines(item) })]
    end

    def item_lines(item)
      first = "- #{item.title} (#{item.who})"
      first += ": #{item.facts.join(", ")}" if item.facts.any?
      [first, *item.notes.map { |note| "  #{note}" }]
    end
  end
end
