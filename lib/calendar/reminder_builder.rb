# frozen_string_literal: true

require_relative "../field_lookup"
require_relative "../to_dos"
require_relative "matching_children"
require_relative "text_cleaner"
require_relative "wall_clock"

module SchoolBell
  module Calendar
    # The all-day entry for a to-do's due date (BL-003).
    class ReminderBuilder
      include MatchingChildren

      # 9pm the day before, counted back from the start of an all-day entry.
      ALERT_MINUTES = (24 - ToDos::ALERT_HOUR) * 60

      def build(data)
        due = ToDos.due_date(data.to_h.transform_keys(&:to_sym))
        raise InvalidEventError, "This to-do has no date. Edit it to add one first." unless due

        children = matching_children(data)
        {
          "summary" => summary(data, children), "description" => description(data, children),
          "start" => day(due), "end" => day(due + 1), "transparency" => "transparent",
          "reminders" => { "useDefault" => false,
                           "overrides" => [{ "method" => "popup", "minutes" => ALERT_MINUTES }] }
        }
      end

      private

      def day(date)
        { "date" => date.iso8601, "dateTime" => nil, "timeZone" => nil }
      end

      def summary(data, children)
        names = children.map { |child| child[:name] }.uniq
        title = "Due: #{FieldLookup.field(data, :title).to_s.strip}"
        names.empty? ? title : "#{title} (#{names.join(", ")})"
      end

      def description(data, children)
        lines = []
        lines << "For: #{children.map { |child| for_line_entry(child) }.join(", ")}" if children.any?
        text = TextCleaner.clean(ToDos.wording(data.to_h.transform_keys(&:to_sym)))
        lines << text unless text.empty?
        lines.join("\n")
      end
    end
  end
end
