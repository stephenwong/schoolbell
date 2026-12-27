# frozen_string_literal: true

require "date"
require "yaml"
require_relative "../../lib/extraction/sanitizer"
require_relative "../../lib/ingestion/heading_date_parser"
require_relative "../../lib/ingestion/html_extractor"
require_relative "../../lib/ingestion/image_picker"
require_relative "scorer"

module SchoolBell
  module Evals
    # A test newsletter: a folder with page.html, images/ and key.yml. Everything that
    # the app does to a page before and after the AI is done by the app's own code.
    class Newsletter
      # Any address does, as long as the images are on the same site.
      ADDRESS = "https://school.example.edu.au/newsletter"
      # The app can't use any other kind, such as a GIF, so it leaves those out.
      MIME_TYPES = {
        ".webp" => "image/webp", ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg"
      }.freeze

      attr_reader :name, :scan_date, :kind, :corrections

      # In date order. One without a key yet can't be scored, so it is left out.
      def self.all(folder)
        Dir[File.join(folder, "*", "key.yml")].map { |file| new(File.dirname(file)) }.sort_by(&:scan_date)
      end

      def initialize(folder)
        @folder = folder
        @name = File.basename(folder)
        @key = YAML.safe_load_file(File.join(folder, "key.yml"))
        @scan_date = Date.iso8601(@key.fetch("scan_date"))
        @kind = @key.fetch("kind")
        @corrections = Array(@key["corrections"])
        raise ArgumentError, "#{name}: kind must be open, held_back or example" unless %w[open held_back
                                                                                          example].include?(kind)

        @scorer = Scorer.new(@key)
      end

      def held_back? = kind == "held_back"

      # A made-up one shows how the command works, but says little about a model.
      def example? = kind == "example"

      # What the app would send: text, images and the printed date.
      def request
        page = Ingestion::HtmlExtractor.new.extract!(File.binread(File.join(@folder, "page.html")), source_url: ADDRESS)
        images = Ingestion::ImagePicker.pick(page[:image_urls]) { |address| image(File.basename(address)) }
        { text: page[:text], images: images,
          issue_date: Ingestion::HeadingDateParser.parse(page[:heading], reference_date: Date.today) }
      end

      def score(raw_answer, issue_date)
        @scorer.score(Extraction::Sanitizer.new.sanitize(raw_answer, issue_date: issue_date))
      end

      def score_failure = @scorer.score_failure

      private

      def image(file)
        path = File.join(@folder, "images", file)
        mime_type = MIME_TYPES[File.extname(file).downcase]
        { mime_type: mime_type, data: File.binread(path) } if mime_type && File.file?(path)
      end
    end
  end
end
