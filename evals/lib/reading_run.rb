# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "eval_clock"
require_relative "tries"

module SchoolBell
  module Evals
    # Has one model read the newsletters, and keeps every answer on disk. An answer is
    # used again until what is sent changes, so scoring again costs nothing.
    class ReadingRun
      # The app stops reading this long into a scan.
      READING_SECONDS = 40
      MARKER_REGEX = /(NEWSLETTER DATA \()\h{16}(\))/

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(setup, newsletters, runs:, folder:, limit:, tries:, api_key: nil, retry_failed: false)
        @setup = setup
        @newsletters = newsletters
        @runs = runs
        @folder = File.join(folder, setup.name)
        @limit = limit
        @tries = tries
        @api_key = api_key
        @retry_failed = retry_failed
      end

      # How many answers still have to be paid for.
      def missing
        @newsletters.sum { |newsletter| files(newsletter).count { |file| !saved?(file) } }
      end

      # {newsletter => [one record for each run]}
      def answers
        @newsletters.to_h do |newsletter|
          EvalClock.at(newsletter.scan_date) do
            request = newsletter.request
            records = files(newsletter, request).map do |file|
              saved?(file) ? JSON.parse(File.read(file)) : ask(request, file)
            end
            [newsletter, records.map { |record| with_score(newsletter, record) }]
          end
        end
      end

      private

      def files(newsletter, request = nil)
        digest = EvalClock.at(newsletter.scan_date) { digest_of(request || newsletter.request) }
        (1..@runs).map { |run| File.join(@folder, "#{newsletter.name}-#{digest}-run#{run}.json") }
      end

      def digest_of(request)
        payload = client.send(:build_payload, request[:text], **request.slice(:images, :issue_date))
        sent = JSON.generate(["openrouter", @setup.model, payload]).gsub(MARKER_REGEX, '\1\2')
        Digest::SHA256.hexdigest(sent)[0, 12]
      end

      def saved?(file)
        File.file?(file) && !(@retry_failed && JSON.parse(File.read(file))["error"])
      end

      def client
        @client ||= @setup.client(api_key: @api_key, limit: @limit, tries: @tries)
      end

      def ask(request, file)
        @limit.estimate = @setup.estimate_usd
        record = { "issue_date" => request[:issue_date] }
        # Only a failed answer that is being asked again has a file already.
        record["retried"] = true if File.file?(file)
        begin
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + READING_SECONDS
          record["raw"] = client.extract(request[:text], deadline: deadline, **request.slice(:images, :issue_date))
        rescue Extraction::ExtractionError => e
          record["error"] = e.message
        end
        record["tries"] = @tries.take
        refuse!(record)
        FileUtils.mkdir_p(@folder)
        File.write(file, JSON.pretty_generate(record))
        record
      end

      def refuse!(record)
        return unless record["error"] && Tries.refused?(record["tries"])

        raise NotTheModelsFault,
              "#{@setup.name}: #{record["error"]}"
      end

      def with_score(newsletter, record)
        return record.merge("score" => newsletter.score_failure) unless record["raw"]

        record.merge("score" => newsletter.score(record["raw"], record["issue_date"]))
      rescue Extraction::SanitizationError => e
        record.merge("error" => e.message, "score" => newsletter.score_failure)
      end
    end
  end
end
