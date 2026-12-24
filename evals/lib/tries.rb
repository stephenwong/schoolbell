# frozen_string_literal: true

module SchoolBell
  module Evals
    # The key, the credit or the model's settings were refused, or there is no
    # connection. That says nothing about how good the model is, so nothing is saved.
    class NotTheModelsFault < StandardError; end

    # Keeps the facts of every call to a model. The app's OpenRouter clients write to
    # it as if it were the app's log.
    class Tries
      REFUSED = [*%w[400 401 402 403 404].map { |code| "HTTP #{code}" }, "connection error"].freeze

      def self.refused?(tries)
        tries.empty? || REFUSED.include?(tries.last["outcome"])
      end

      def initialize(limit)
        @limit = limit
        @list = []
      end

      def info(event:, message: nil, **facts) # rubocop:disable Lint/UnusedMethodArgument
        return unless event == "ai_call"

        @limit.settle(facts[:cost_usd])
        @list << facts.transform_keys(&:to_s)
      end

      # The calls since this was last asked.
      def take
        @list.tap { @list = [] }
      end
    end
  end
end
