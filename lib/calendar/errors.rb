# frozen_string_literal: true

module SchoolBell
  module Calendar
    class InvalidEventError < StandardError; end

    class SyncError < StandardError
      attr_reader :status_code

      def initialize(message = nil, status_code: nil)
        super(message)
        @status_code = status_code
      end
    end
  end
end
