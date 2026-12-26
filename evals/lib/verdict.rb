# frozen_string_literal: true

module SchoolBell
  module Evals
    # Adds up one model's scores and checks them against the hard rules.
    class Verdict
      # A model can answer differently each time.
      MIN_RUNS = 3

      attr_reader :setup, :answers

      def initialize(setup, answers)
        @setup = setup
        @answers = answers
      end

      # {rule => problem, or nil when it passes}
      def rules(live)
        { "Finishes every newsletter in time" => time_problem, "Gets no dates wrong" => date_problem,
          "Misses no more than the live model" => miss_problem(live),
          "States nothing that the newsletter doesn't" => note_problem }
      end

      def passes?(live) = full_test? && rules(live).values.none?

      # Only a test that includes the newsletters held back from tuning counts.
      def full_test?
        answers.keys.any?(&:held_back?) && answers.keys.none?(&:example?) &&
          answers.values.all? { |records| records.size >= MIN_RUNS }
      end

      def total(kind, only: ->(_newsletter) { true })
        scores(only).sum { |score| Array(score[kind]).size }
      end

      def failures
        records.select { |record| record["error"] || record["tries"].any? { |tried| tried["outcome"] == "timeout" } }
      end

      # For each newsletter read. A failed read only counts towards the misses.
      def average(kind)
        found = scores.filter_map { |score| score[kind] }
        mean(kind == :events ? found : found.map(&:size))
      end

      def average_seconds = mean(seconds)

      def slowest = seconds.max

      def average_cost
        mean(records.map { |record| record["tries"].sum { |tried| tried["cost_usd"].to_f } })
      end

      private

      def records = answers.values.flatten

      def scores(only = ->(_newsletter) { true })
        answers.select { |newsletter, _records| only.call(newsletter) }.values.flatten.map { |one| one["score"] }
      end

      def seconds = records.map { |record| record["tries"].sum { |tried| tried["seconds"].to_f } }

      def mean(numbers) = numbers.empty? ? nil : numbers.sum.fdiv(numbers.size)

      def time_problem
        "#{failures.size} of #{records.size} reads failed or ran out of time" if failures.any?
      end

      def date_problem
        count = total(:wrong_dates)
        "#{count} wrong #{count == 1 ? "date" : "dates"}" if count.positive?
      end

      def note_problem
        count = total(:unstated_notes)
        "#{count} #{count == 1 ? "note" : "notes"} where nothing is stated" if count.positive?
      end

      # Misses alone too, so that a model can't make up for them with better times.
      def miss_problem(live)
        return "not compared with the live model" unless live

        groups = { "" => ->(_newsletter) { true }, " in the held-back newsletters" => :held_back?.to_proc }
        problems = groups.flat_map do |where, only|
          misses, live_misses = [self, live].map { |verdict| verdict.total(:missed, only: only) }
          late, live_late = [self, live].map { |verdict| verdict.total(:wrong_times, only: only) }
          [("#{misses} missed against #{live_misses}#{where}" if misses > live_misses),
           ("#{misses + late} missed or at the wrong time against #{live_misses + live_late}#{where}" if
             misses + late > live_misses + live_late)]
        end
        problems.compact.first
      end
    end
  end
end
