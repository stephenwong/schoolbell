# frozen_string_literal: true

module SchoolBell
  # Process-boot monotonic timestamps for the BL-021 `app_boot` log line.
  # Lives on its own module (never frozen, unlike `App` which `rack_app`
  # freezes) and is only populated by the `config.ru` entrypoint, so
  # every other boot path (specs, direct `rack_app` calls) stays silent.
  module BootTiming
    class << self
      attr_accessor :started_at, :required_at

      def now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      # Returns [started_at, required_at] and clears both, so a second
      # `rack_app` call in the same process cannot emit a duplicate line.
      # Atomic so even concurrent `rack_app` calls emit at most once.
      def take
        mutex.synchronize do
          pair = [started_at, required_at]
          self.started_at = nil
          self.required_at = nil
          pair
        end
      end

      private

      def mutex
        @mutex ||= Mutex.new
      end
    end
  end
end
