# frozen_string_literal: true

require "fileutils"
require "optparse"
require_relative "duplicate_test"
require_relative "newsletter"
require_relative "reading_run"
require_relative "report"
require_relative "setup"
require_relative "spend_limit"
require_relative "tries"
require_relative "verdict"

module SchoolBell
  module Evals
    # `bundle exec ruby evals/run.rb muse-ember-high`
    class Command
      ROOT = File.expand_path("../..", __dir__)
      # Real newsletters, rewritten so that they name nobody. They stay out of git.
      PRIVATE_FOLDER = File.join(ROOT, "working-docs", "evals")
      EXAMPLES = File.join(ROOT, "evals", "newsletters")
      MAX_USD = 2.0
      RUNS = 3
      KEY_NAME = "OPENROUTER_API_KEY"
      NO_KEY = "The evals need #{KEY_NAME} in .env.local.".freeze

      # A problem to show without a stack trace.
      class Stop < StandardError; end

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(arguments, input: $stdin, output: $stdout, env: ENV, private_folder: PRIVATE_FOLDER,
                     key_file: File.join(ROOT, ".env.local"))
        @input = input
        @output = output
        @env = env
        @folder = private_folder
        @key_file = key_file
        @options = { runs: RUNS }
        @names = parser.parse(arguments, into: @options)
        @limit = SpendLimit.new(MAX_USD)
        @tries = Tries.new(@limit)
      end

      # The exit status: 1 when the model does not pass, 0 when it does or when there
      # is no verdict to give.
      def run
        raise Stop, "The evals cost money, so they never run in CI." if @env["CI"]
        raise Stop, parser.to_s unless @names.one?
        raise Stop, "--runs must be 1 or more." unless @options[:runs].positive?

        @options[:duplicates] ? test_duplicates : test_reading
      rescue ArgumentError, NotTheModelsFault, SpendLimitReached => e
        raise Stop, e.message
      end

      private

      def parser
        @parser ||= OptionParser.new do |options|
          options.banner = "Usage: bundle exec ruby evals/run.rb MODEL [options]"
          options.separator "MODEL is a name from evals/models.yml."
          options.on("--all", "Include the held-back newsletters. Only this run can pass a model.")
          options.on("--duplicates", "Test how it spots duplicates, instead of how it reads newsletters")
          options.on("--runs N", Integer, "Read each newsletter this many times (default #{RUNS})")
          options.on("--retry-failed", "Ask again where a saved answer is a failure. The report says so.")
          options.on("--without-live", "Don't compare with the live model")
        end
      end

      def test_reading
        setup = Setup.find("readers", @names.first)
        runs = [setup, live_for("readers", setup)].compact.map { |one| reading_run(one) }
        confirm(runs.to_h { |one, run| [one, run.missing] })
        verdict, live = runs.map { |one, run| Verdict.new(one, run.answers) }
        report = Report.new(verdict, live)
        save(report, setup)
        live && verdict.full_test? && !verdict.passes?(live) ? 1 : 0
      end

      def reading_run(setup)
        answers = File.join(@folder, "results", "answers")
        run = ReadingRun.new(setup, newsletters, runs: @options[:runs], folder: answers,
                                                 limit: @limit, tries: @tries, api_key: key,
                                                 retry_failed: @options[:"retry-failed"])
        raise Stop, NO_KEY if run.missing.positive? && key.nil?

        [setup, run]
      end

      # Without the private ones, as in a fresh clone, the made-up ones show how it works.
      def newsletters
        @newsletters ||= begin
          own = Newsletter.all(File.join(@folder, "newsletters"))
          own = own.reject(&:held_back?) unless @options[:all]
          own.empty? ? Newsletter.all(EXAMPLES) : own
        end
      end

      def live_for(job, setup)
        live = Setup.live(job)
        live unless @options[:"without-live"] || live.name == setup.name
      end

      def test_duplicates
        setups = Setup.find("scorers", @names.first).then { |setup| [setup, live_for("scorers", setup)].compact }
        raise Stop, NO_KEY unless key

        tests = setups.map { |setup| DuplicateTest.new(setup, limit: @limit, tries: @tries, api_key: key) }
        confirm(tests.to_h { |test| [test.setup, test.size] })
        test, live = tests
        tests.each { |one| print_duplicates(one) }
        problem = test.problem(live)
        @output.puts "", duplicate_headline(test, live, problem)
        problem ? 1 : 0
      end

      def duplicate_headline(test, live, problem)
        name = test.setup.name
        return "#{name} does NOT pass. #{problem}" if problem

        live || test.setup.live? ? "#{name} PASSES." : "#{name} made no serious mistakes, but wasn't compared."
      end

      def print_duplicates(test)
        @output.puts "", "#{test.setup.name}, #{test.size} made-up cases"
        test.result.each do |kind, pairs|
          @output.puts "  #{kind}: #{pairs.size}#{" (#{pairs.join("; ")})" if pairs.any?}"
        end
      end

      def confirm(calls)
        calls = calls.reject { |_setup, count| count.zero? }
        return @output.puts("Every answer is saved already, so this costs nothing.") if calls.empty?

        cost = calls.sum { |setup, count| setup.estimate_usd * count }
        asked = calls.map { |setup, count| "#{count} calls to #{setup.name}" }.join(" and ")
        @output.print "This makes #{asked}, for about #{dollars(cost)}. " \
                      "It stops at #{dollars(MAX_USD)}. Go ahead? (y/n) "
        raise Stop, "Nothing was sent." unless @input.gets.to_s.strip.match?(/\Ay(es)?\z/i)
      end

      def save(report, setup)
        file = File.join(@folder, "results", "#{setup.name}.md")
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, report.to_s)
        @output.puts "", report.headline, "Spent #{dollars(@limit.spent)}. The report is in #{file}"
      end

      def dollars(usd) = format("$%<usd>.2f", usd: usd)

      # From one line only, so that a blank key can't pick up the secret below it.
      def key
        saved = File.read(@key_file)[/^\s*(?:export\s+)?#{KEY_NAME}[ \t]*=[ \t]*["']?([^"'\s#]+)/, 1] if
          File.file?(@key_file)
        saved || @env[KEY_NAME]
      end
    end
  end
end
