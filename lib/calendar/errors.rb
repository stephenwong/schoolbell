# frozen_string_literal: true

module SchoolBell
  module Calendar
    class InvalidEventError < StandardError; end

    # Every day of a routine is a day with no school (BL-037). Google would treat
    # an entry with all its days skipped as deleted.
    class NothingLeftError < InvalidEventError
      REASON = "Every day of this routine has no school. Tick “Also on days with no school” to keep it"

      def initialize(message = "#{REASON}.") = super
    end

    class SyncError < StandardError
      attr_reader :status_code

      def initialize(message = nil, status_code: nil)
        super(message)
        @status_code = status_code
      end
    end
  end
end
