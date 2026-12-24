# frozen_string_literal: true

require "yaml"
require_relative "../../lib/extraction/gemini_client"
require_relative "../../lib/extraction/open_router_client"
require_relative "../../lib/extraction/open_router_decisions_client"

module SchoolBell
  module Evals
    # One entry in models.yml: a model on OpenRouter, with its settings.
    class Setup
      FILE = File.expand_path("../models.yml", __dir__)
      READER_SETTINGS = %w[effort temperature].freeze

      attr_reader :name, :model, :estimate_usd

      def self.all(job, file: FILE)
        YAML.safe_load_file(file).fetch(job).map { |name, entry| new(name, entry, job) }
      end

      def self.find(job, name, **)
        setups = all(job, **)
        setups.find { |setup| setup.name == name } ||
          raise(ArgumentError,
                "No #{name.inspect} under #{job} in models.yml. It has: #{setups.map(&:name).join(", ")}")
      end

      # The one the live app uses, which others are compared with.
      def self.live(job, **)
        live = all(job, **).select(&:live?)
        live.one? ? live.first : raise(ArgumentError, "models.yml must mark exactly one of the #{job} as live")
      end

      def initialize(name, entry, job)
        @name = name
        @job = job
        @entry = entry
        @model, @estimate_usd = entry.values_at("model", "estimate_usd")
        return if @model && @estimate_usd.is_a?(Numeric)

        raise ArgumentError, "#{name} in models.yml needs a model and an estimate_usd"
      end

      def live? = @entry["live"] == true

      # The app's own client for this job. `tries` gets a record of every call.
      def client(api_key:, limit:, tries:)
        common = { api_key: api_key, model: model, quota_breaker: limit, logger: tries }
        return Extraction::OpenRouterDecisionsClient.new(**common) unless @job == "readers"

        settings = @entry.slice(*READER_SETTINGS).transform_keys(&:to_sym)
        settings[:prompt] = Extraction::GeminiClient::EXTRACTION_PROMPT if @entry["prompt"] == "gemini"
        Extraction::OpenRouterClient.new(**common, **settings)
      end
    end
  end
end
