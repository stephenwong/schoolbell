# frozen_string_literal: true

require "yaml"
require_relative "../../lib/dedup/duplicate_matcher"
require_relative "tries"

module SchoolBell
  module Evals
    # Puts made-up pairs of events through the app's own duplicate check. The pairs are
    # worded so that the app can't settle them without asking the model.
    class DuplicateTest
      FILE = File.expand_path("../duplicate_pairs.yml", __dir__)
      # What should happen to the new event, and what the app may do with it.
      WANTED = { "same" => %w[merge possible_duplicate], "different" => %w[new possible_duplicate],
                 "keep" => %w[new], "drop" => %w[dropped] }.freeze

      # The matcher's log, which gets a warning when the app's own rules are used.
      class FallbackNote
        attr_reader :used

        def info(**) = nil

        def warn(**) = @used = true
      end

      attr_reader :setup

      def initialize(setup, limit:, tries:, api_key:, pairs: YAML.safe_load_file(FILE))
        @setup = setup
        @limit = limit
        @tries = tries
        @client = setup.client(api_key: api_key, limit: limit, tries: tries)
        @pairs = pairs
      end

      def size = @pairs.size

      # {mistake => [the pairs]}
      def result
        @result ||= begin
          @limit.estimate = setup.estimate_usd
          outcomes = @pairs.to_h { |pair| [pair, outcome(pair)] }
          { "Not answered by the model" => named(outcomes) { |_wanted, action| action == "not answered" },
            "Wrongly merged" => named(outcomes) { |wanted, action| wanted == "different" && action == "merge" },
            "Real event dropped" => named(outcomes) { |wanted, action| wanted != "drop" && action == "dropped" },
            "Duplicate missed" => named(outcomes) { |wanted, action| wanted == "same" && action == "new" },
            "Only marked as a possible duplicate" =>
              named(outcomes) { |wanted, action| wanted == "same" && action == "possible_duplicate" },
            "Advertisement or roster kept" =>
              named(outcomes) { |wanted, action| wanted == "drop" && action != "dropped" && action != "not answered" } }
        end
      end

      # A merge or a drop can't be undone by a parent, so there can be none of those.
      def problem(live)
        fatal = ["Not answered by the model", "Wrongly merged", "Real event dropped"].find { |kind| result[kind].any? }
        return "#{fatal}: #{result[fatal].size}" if fatal
        return unless live

        missed, live_missed = [self, live].map { |test| test.result["Duplicate missed"].size }
        "#{missed} duplicates missed against #{live_missed}" if missed > live_missed
      end

      private

      def named(outcomes)
        outcomes.filter_map { |pair, action| pair["name"] if yield(pair["wanted"], action) }
      end

      # The matcher hides a failed call or an unusable answer by using its own rules, so
      # check that the model really answered.
      def outcome(pair)
        saved = pair["saved"] ? [pair["saved"].merge("status" => "approved")] : []
        note = FallbackNote.new
        matched = Dedup::DuplicateMatcher.new(decisions_client: @client, logger: note).match_all(
          events: [pair["new"]], routines: [], existing_notices: saved, existing_routines: []
        )
        tries = @tries.take
        if tries.any? && Tries.refused?(tries)
          raise NotTheModelsFault, "#{setup.name} was refused (#{tries.last["outcome"]})"
        end
        return "not answered" if note.used || tries.map { |tried| tried["outcome"] } != ["ok"]

        matched[:dropped].any? ? "dropped" : matched[:events].first[:action].to_s
      end
    end
  end
end
