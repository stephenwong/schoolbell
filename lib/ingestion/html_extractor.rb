# frozen_string_literal: true

require "cgi"
require "digest"
require_relative "../validation_constants"
require_relative "candidate_image_extractor"
require_relative "errors"

module SchoolBell
  module Ingestion
    class HtmlExtractor
      MAX_BYTES = ValidationConstants::MAX_NEWSLETTER_HTML_BYTES
      MAX_TEXT_CHARS = 120_000
      MAX_IMAGES = CandidateImageExtractor::MAX_IMAGES
      MIN_IMAGE_DIMENSION = CandidateImageExtractor::MIN_IMAGE_DIMENSION

      HTML_MARKER_REGEX = /<(?:!doctype\s+html|html|head|body|main|article|section|div|p)\b/i
      # An <svg/> that closes itself has nothing in it to leave out.
      NOISE_OPEN_REGEX = %r{<(!--|(?:script|style|noscript|svg|iframe|head)(?=[\s/>]))(?!(?<=svg)[^<>]*/>)}i
      NOISE_CLOSE_REGEXES = %w[script style noscript svg iframe head].to_h do |tag|
        [tag, %r{</#{tag}(?=[\s/>])[^>]*>}i]
      end.merge("!--" => /(?<=<!--)-?>|--!?>/).freeze
      BLOCK_TAGS = %w[p div li tr h1 h2 h3 h4 h5 h6 section article header footer table thead tbody].freeze
      BLOCK_BOUNDARY_REGEX = %r{(?:<br\s*/?>|</(?:#{BLOCK_TAGS.join("|")})>)}i
      CELL_SEPARATOR_REGEX = %r{</(?:td|th)>}i
      REST_OF_TAG = CandidateImageExtractor::REST_OF_TAG
      TAG_REGEX = %r{<(?=[a-zA-Z/!?])#{REST_OF_TAG}}
      NAMED_ENTITIES = {
        "nbsp" => "\u00A0", "ensp" => "\u2002", "emsp" => "\u2003", "thinsp" => "\u2009",
        "ndash" => "\u2013", "mdash" => "\u2014", "lsquo" => "\u2018", "rsquo" => "\u2019",
        "ldquo" => "\u201C", "rdquo" => "\u201D", "sbquo" => "\u201A", "bdquo" => "\u201E",
        "hellip" => "\u2026", "bull" => "\u2022", "middot" => "\u00B7", "dagger" => "\u2020",
        "permil" => "\u2030", "copy" => "\u00A9", "reg" => "\u00AE", "trade" => "\u2122",
        "deg" => "\u00B0", "times" => "\u00D7", "divide" => "\u00F7", "plusmn" => "\u00B1",
        "cent" => "\u00A2", "pound" => "\u00A3", "euro" => "\u20AC", "yen" => "\u00A5",
        "sect" => "\u00A7", "para" => "\u00B6", "laquo" => "\u00AB", "raquo" => "\u00BB",
        "iexcl" => "\u00A1", "iquest" => "\u00BF", "eacute" => "\u00E9", "egrave" => "\u00E8"
      }.freeze
      NAMED_ENTITY_REGEX = /&([A-Za-z][A-Za-z0-9]+);/
      BASE_REGEX = /<(?i:base)(?=\s)#{REST_OF_TAG}/
      H1_REGEX = %r{<h1\b#{REST_OF_TAG}(.*?)</h1\s*>}im

      def initialize(candidate_image_extractor: CandidateImageExtractor.new)
        @candidate_image_extractor = candidate_image_extractor
      end

      def extract!(raw_html, source_url: nil)
        data = normalize_and_check_bounds(raw_html)
        validate_html!(data)
        stripped = strip_comments_and_noise(data)
        text = extract_clean_text(stripped)
        raise HtmlExtractionError, "HTML newsletter contains no readable text" if text.empty?

        {
          sha256: Digest::SHA256.hexdigest(text),
          byte_size: data.bytesize,
          char_count: text.length,
          text: text,
          heading: extract_heading(stripped),
          image_urls: @candidate_image_extractor.extract_candidate_images(stripped, source_url,
                                                                          base_tag: base_tag(data, stripped))
        }
      rescue Regexp::TimeoutError
        raise HtmlExtractionError, "HTML extraction timed out"
      end

      private

      def normalize_and_check_bounds(raw_html)
        raise HtmlExtractionError, "HTML content cannot be empty" if raw_html.nil? || raw_html.empty?

        bytes = raw_html.b
        raise HtmlExtractionError, "HTML exceeds #{MAX_BYTES} byte limit" if bytes.bytesize > MAX_BYTES

        ValidationConstants.scrub_utf8_copy(bytes)
      end

      def validate_html!(html)
        raise HtmlExtractionError, "Content does not appear to be valid HTML" unless HTML_MARKER_REGEX.match?(html)
      end

      # One pass that leaves out comments and noise blocks. Whichever opens
      # first wins, so a "<!--" inside a script doesn't start a comment. An
      # opening with no close is ordinary text, and is looked for only once,
      # which keeps a page full of them quick.
      def strip_comments_and_noise(html)
        result = String.new(encoding: html.encoding)
        never_closed = Set.new
        pos = 0
        while (opening_start = html.byteindex(NOISE_OPEN_REGEX, pos))
          kind = Regexp.last_match(1).downcase
          opening_end = Regexp.last_match.byteoffset(0).last
          result << html.byteslice(pos...opening_start)
          pos = opening_end
          if !never_closed.include?(kind) && html.byteindex(NOISE_CLOSE_REGEXES.fetch(kind), opening_end)
            pos = Regexp.last_match.byteoffset(0).last
            result << (kind == "!--" ? " " : "\n")
          else
            never_closed << kind
            result << html.byteslice(opening_start...opening_end)
          end
        end
        result << html.byteslice(pos..)
      end

      # The tag that says where the page's addresses start from. It is in the
      # head, which isn't part of the text.
      def base_tag(html, stripped)
        head_start = html.byteindex(/<head(?=[\s>])/i)
        return stripped[BASE_REGEX] unless head_start

        head_end = html.byteindex(%r{</head(?=[\s>])}i, head_start) || html.bytesize
        strip_comments_and_noise(html.byteslice(head_start...head_end))[BASE_REGEX]
      end

      # Curated named entities are decoded BEFORE CGI in a single pass;
      # the five CGI names (amp/lt/gt/quot/apos) are excluded so that
      # e.g. &amp;ndash; stays the literal text &ndash; after CGI runs.
      # Applied at text sites only (body + heading), never to image src.
      def decode_html_entities(text)
        curated = text.gsub(NAMED_ENTITY_REGEX) do |entity|
          NAMED_ENTITIES.fetch(Regexp.last_match(1).downcase, entity)
        end
        # A number code can stand for something that isn't valid text, or use the
        # Windows numbering for a quote or dash, as older editors do.
        CGI.unescapeHTML(curated).scrub("").gsub(/[\u0080-\u009F]/) do |char|
          char.ord.chr.encode(Encoding::UTF_8, Encoding::Windows_1252, undef: :replace, replace: "")
        end
      end

      def extract_clean_text(stripped_html)
        cleaned = stripped_html.gsub(CELL_SEPARATOR_REGEX, " | ")
                               .gsub(BLOCK_BOUNDARY_REGEX, "\n")
                               .gsub(TAG_REGEX, " ")
        decoded = decode_html_entities(cleaned)
        normalize_whitespace(decoded).slice(0, MAX_TEXT_CHARS)
      end

      # First <h1> from the post-noise document (head/script/style already
      # stripped), cleaned like body text and scrubbed of control/bidi
      # characters since it bypasses the extraction Sanitizer.
      def extract_heading(stripped_html)
        match = H1_REGEX.match(stripped_html)
        return nil unless match

        cleaned = decode_html_entities(match[1].gsub(TAG_REGEX, " "))
        cleaned = cleaned.gsub(ValidationConstants::CONTROL_AND_BIDI_REGEX, "")
        text = cleaned.gsub(/[\s\u00A0]+/, " ").strip
        return nil if text.empty?

        text.slice(0, ValidationConstants::MAX_TITLE_LENGTH)
      end

      def normalize_whitespace(text)
        text.gsub(/\r\n?/, "\n")
            .split("\n")
            .map { |line| line.gsub(/[ \t\u00A0]+/, " ").strip }
            .reject(&:empty?)
            .join("\n")
      end
    end
  end
end
