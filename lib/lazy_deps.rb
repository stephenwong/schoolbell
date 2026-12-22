# frozen_string_literal: true

require "monitor"

module SchoolBell
  # Hash-like lazy dependency container (BL-021 Phase 1): builders run on
  # first `[]` access (exactly once, thread-safely) and results are
  # memoized. `keys`/`key?` never build. Builders receive the container
  # itself so sibling deps resolve through the same memoization.
  class LazyDeps
    def initialize(builders)
      @builders = builders
      @built = {}
      @monitor = Monitor.new
    end

    def [](key)
      @monitor.synchronize do
        return @built[key] if @built.key?(key)

        builder = @builders.fetch(key) { raise KeyError, "unknown dependency: #{key.inspect}" }
        @built[key] = builder.call(self)
      end
    end

    def key?(key)
      @built.key?(key) || @builders.key?(key)
    end

    def keys
      (@builders.keys | @built.keys)
    end
  end
end
