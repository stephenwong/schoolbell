# frozen_string_literal: true

require "date"

module SchoolBell
  module Evals
    # Makes the whole process believe that it is the day a newsletter was scanned, so
    # that an old test newsletter gets the same answer whenever it is run. Only the
    # date changes: time limits and secure connections need the real clock. It affects
    # every thread, so newsletters are read one at a time.
    module EvalClock
      def self.at(date)
        real_today = Date.method(:today)
        Date.define_singleton_method(:today) { |*| date }
        yield
      ensure
        Date.define_singleton_method(:today, real_today)
      end
    end
  end
end
