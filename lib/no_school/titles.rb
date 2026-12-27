# frozen_string_literal: true

module SchoolBell
  class NoSchool
    # Which titles suggest a day off. A title only suggests the tick, so one that
    # this misses just needs a parent to tick the box.
    module Titles
      # "No school" alone would also find "No school banking" and "No School Uniform Day".
      DAY_OFF = /
        \b(?:pupil|student)[\s-]+free\b(?![\s-]+dress\b)
        |\bno\s+school\b(?=\s*(?:\z|[[:punct:]]|(?:for|on|today|tomorrow|(?:mon|tues|wednes|thurs|fri)day)\b))
        |\b(?:school|staff)\s+development\s+days?\b
        |\bpublic\s+holiday\b
      /xi
      # A deadline, or care for that day, isn't on the day off itself.
      SOMETHING_ELSE = /\b(?:cancell?ed|oosh|oshc|care|bookings?|rsvp|closes?|closing|due(?!\s+to\b))\b/i

      def suggested_by?(title)
        title = title.to_s
        DAY_OFF.match?(title) && !SOMETHING_ELSE.match?(title)
      end
    end
  end
end
