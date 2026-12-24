# frozen_string_literal: true

module SchoolBell
  module Evals
    # Not one of the app's own errors, because the app hides some of those by falling
    # back to its own rules.
    class SpendLimitReached < StandardError; end

    # Stands in for the app's daily limit, which lives in its database and is shared
    # with real scans. This one counts money, for one run of the command.
    class SpendLimit
      attr_reader :spent

      def initialize(max_usd)
        @max_usd = max_usd
        @spent = 0.0
        @estimate = 0.0
      end

      # What the next calls are likely to cost each.
      attr_writer :estimate

      # The clients call this before every try. The likely cost counts until the real
      # one is known, and stays when a try fails without saying what it cost.
      def consume!
        if @spent + @estimate > @max_usd
          raise SpendLimitReached, "Stopped before going over $#{@max_usd.round(2)} ($#{@spent.round(4)} spent)"
        end

        @spent += @estimate
      end

      def settle(usd)
        @spent += usd - @estimate if usd
      end
    end
  end
end
