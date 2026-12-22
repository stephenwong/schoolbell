# frozen_string_literal: true

module SchoolBell
  module Security
    # Shared fail-silent logging for middleware: a nil or raising logger
    # must never change the response path.
    module SafeLog
      def self.warn(logger, event: nil, message: nil, **fields)
        logger&.warn(**event_fields(event, message, fields))
      rescue StandardError
        nil
      end

      def self.info(logger, event: nil, message: nil, **fields)
        logger&.info(**event_fields(event, message, fields))
      rescue StandardError
        nil
      end

      def self.error_event(logger, error, event:, message:, **fields)
        logger&.error(event: event, message: message, error_class: error.class.name, **fields)
      rescue StandardError
        nil
      end

      def self.event_fields(event, message, fields)
        result = {}
        result[:event] = event unless event.nil?
        result[:message] = message unless message.nil?
        result.merge!(fields)
        result
      end
      private_class_method :event_fields
    end
  end
end
