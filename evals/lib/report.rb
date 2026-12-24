# frozen_string_literal: true

require_relative "verdict"

module SchoolBell
  module Evals
    # Writes the one-page report of a reading test.
    class Report
      MISTAKES = { missed: "Missed", wrong_dates: "Wrong dates", wrong_times: "Wrong times",
                   repeated: "Listed twice", clutter: "Clutter",
                   wrong_places: "Wrong places", routines: "Weekly routines" }.freeze

      def initialize(verdict, live)
        @verdict = verdict
        @live = live unless live&.setup&.name == verdict.setup.name
      end

      def headline
        return "#{name} is the live model, so it has nothing to be compared with." if @verdict.setup.live?
        return "#{name}: no verdict. That needs --all, #{Verdict::MIN_RUNS} runs and the live model." unless comparable?

        "#{name} #{@verdict.passes?(@live) ? "PASSES" : "does NOT pass"}."
      end

      def to_s
        ["# How well #{name} reads newsletters", headline, rules, numbers, *retried, *details].join("\n\n") << "\n"
      end

      private

      def name = @verdict.setup.name

      def comparable? = @live && @verdict.full_test?

      def retried
        records = [@verdict, @live].compact.flat_map { |verdict| verdict.answers.values.flatten }
        return unless records.any? { |record| record["retried"] }

        "**Failed reads were run again by hand,** so some failures are missing here."
      end

      def rules
        lines = @verdict.rules(@live).map { |rule, problem| "| #{rule} | #{problem ? "No: #{problem}" : "Yes"} |" }
        ["## The three rules", "", "| Rule | Met? |", "|---|---|", *lines].join("\n")
      end

      def numbers
        columns = [@verdict, @live].compact
        rows = { "Events found" => :events, "Missed" => :missed, "Wrong dates" => :wrong_dates,
                 "Wrong times" => :wrong_times, "Clutter" => :clutter, "Listed twice" => :repeated }
               .map { |label, kind| row(label, columns.map { |column| one_place(column.average(kind)) }) }
        ["## For each newsletter, on average", "",
         row("", columns.map { |column| column.setup.name }), "|---|#{"---|" * columns.size}", *rows,
         row("Time", columns.map { |column| "#{one_place(column.average_seconds)} s" }),
         row("Slowest", columns.map { |column| "#{one_place(column.slowest)} s" }),
         row("Cost", columns.map { |column| format("%.2fc", column.average_cost * 100) })].join("\n")
      end

      def row(label, cells) = "| #{[label, *cells].join(" | ")} |"

      def one_place(number) = number ? format("%.1f", number) : "–"

      def details
        @verdict.answers.map do |newsletter, records|
          kind = " (held back)" if newsletter.held_back?
          ["## #{newsletter.name}#{kind}", *failure_lines(records), *mistake_lines(records),
           *newsletter.corrections.map { |line| "**Key corrected:** #{line}" }].join("\n\n")
        end
      end

      def failure_lines(records)
        records.each_with_index.filter_map do |record, index|
          "**Run #{index + 1} failed:** #{record["error"]}" if record["error"]
        end
      end

      # The same mistake in several runs gets one line.
      def mistake_lines(records)
        scores = records.filter_map { |record| record["score"] }
        lines = MISTAKES.filter_map do |kind, label|
          counts = scores.flat_map { |score| score[kind].uniq }.tally
          next if counts.empty?

          ["**#{label}**", "", *counts.map { |line, count| "* #{line} (#{count} of #{records.size} runs)" }].join("\n")
        end
        lines.empty? ? ["No mistakes."] : lines
      end
    end
  end
end
