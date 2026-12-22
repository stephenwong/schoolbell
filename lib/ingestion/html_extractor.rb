# frozen_string_literal: true

require "cgi"
require "digest"
require "uri"
require_relative "../validation_constants"

module SchoolBell
  module Ingestion
    class HtmlExtractionError < StandardError; end

    class HtmlExtractor
      MAX_BYTES = 5 * 1024 * 1024
      MAX_TEXT_CHARS = 120_000
      MAX_IMAGES = 6
      MIN_IMAGE_DIMENSION = 250

      HTML_MARKER_REGEX = /<(?:!doctype\s+html|html|head|body|main|article|section|div|p)\b/i
      NOISE_OPEN_REGEX = /<(script|style|noscript|svg|iframe|head)\b[^>]*>/im
      NOISE_CLOSE_REGEXES = %w[script style noscript svg iframe head].to_h do |tag|
        [tag, %r{</#{tag}\s*>}i]
      end.freeze
      COMMENT_REGEX = /<!--.*?-->/m
      BLOCK_TAGS = %w[p div li tr h1 h2 h3 h4 h5 h6 section article header footer table thead tbody].freeze
      BLOCK_BOUNDARY_REGEX = %r{(?:<br\s*/?>|</(?:#{BLOCK_TAGS.join("|")})>)}i
      CELL_SEPARATOR_REGEX = %r{</(?:td|th)>}i
      TAG_REGEX = %r{<(?=[a-zA-Z/!?])(?:[^>"']|"[^"]*"|'[^']*')*>}
      EXCLUDED_IMAGE_CONTAINER_REGEX = %r{
        <(header|footer|nav)\b[^>]*>.*?</\1> |
        <div\b[^>]*class=["'][^"']*(?:ug-gallery|unitegallery|swiper|sponsor|advert)[^"']*["'][^>]*>.*?</div>
      }imx
      IMG_TAG_REGEX = /<img\b(?:[^>"']|"[^"]*"|'[^']*')*>/i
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
      H1_REGEX = %r{<h1\b(?:[^>"']|"[^"]*"|'[^']*')*>(.*?)</h1\s*>}im
      BIDI_CONTROL_REGEX = /[\u200E\u200F\u202A-\u202E\u2066-\u2069\uFEFF]/
      CONTROL_REGEX = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/
      ATTR_REGEX = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/
      ATTR_NAMES = %w[src width height].freeze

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
          image_urls: extract_candidate_images(stripped, source_url)
        }
      rescue Regexp::TimeoutError
        raise HtmlExtractionError, "HTML extraction timed out"
      end

      private

      def normalize_and_check_bounds(raw_html)
        raise HtmlExtractionError, "HTML content cannot be empty" if raw_html.nil? || raw_html.empty?

        bytes = raw_html.b
        raise HtmlExtractionError, "HTML exceeds #{MAX_BYTES} byte limit" if bytes.bytesize > MAX_BYTES

        bytes.force_encoding(Encoding::UTF_8).scrub("")
      end

      def validate_html!(html)
        raise HtmlExtractionError, "Content does not appear to be valid HTML" unless HTML_MARKER_REGEX.match?(html)
      end

      def strip_comments_and_noise(html)
        strip_noise_blocks(html.gsub(COMMENT_REGEX, " "))
      end

      # Single-pass linear scan: leftmost noise opening, then its first
      # matching close; text outside noise blocks is emitted once. An
      # opening with no close keeps the remainder verbatim (matching the
      # old single-unclosed-tag semantics and well-formed blocks, incl.
      # scripts containing a<b) without rescanning to EOF per opener.
      def strip_noise_blocks(html)
        result = String.new(encoding: html.encoding)
        pos = 0
        while pos < html.length
          match = NOISE_OPEN_REGEX.match(html, pos)
          unless match
            result << html[pos..]
            break
          end

          result << html[pos...match.begin(0)]
          close_match = NOISE_CLOSE_REGEXES.fetch(match[1].downcase).match(html, match.end(0))
          unless close_match
            result << html[match.begin(0)..]
            break
          end

          result << "\n"
          pos = close_match.end(0)
        end
        result
      end

      # Curated named entities are decoded BEFORE CGI in a single pass;
      # the five CGI names (amp/lt/gt/quot/apos) are excluded so that
      # e.g. &amp;ndash; stays the literal text &ndash; after CGI runs.
      # Applied at text sites only (body + heading), never to image src.
      def decode_html_entities(text)
        curated = text.gsub(NAMED_ENTITY_REGEX) do |entity|
          NAMED_ENTITIES.fetch(Regexp.last_match(1).downcase, entity)
        end
        CGI.unescapeHTML(curated)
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
        cleaned = cleaned.gsub(BIDI_CONTROL_REGEX, "").gsub(CONTROL_REGEX, "")
        text = cleaned.gsub(/[\s ]+/, " ").strip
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

      def extract_candidate_images(stripped_html, source_url)
        base_uri = parse_base_uri(source_url)
        return [] unless base_uri

        scrubbed = scrub_excluded_image_containers(stripped_html)
        return [] unless scrubbed

        urls = scrubbed.scan(IMG_TAG_REGEX).filter_map { |tag| candidate_image_url(tag, base_uri) }
        urls.uniq.first(MAX_IMAGES)
      end

      def scrub_excluded_image_containers(html)
        html.gsub(EXCLUDED_IMAGE_CONTAINER_REGEX, "")
      rescue Regexp::TimeoutError
        nil
      end

      def parse_base_uri(source_url)
        return nil if source_url.nil? || source_url.to_s.strip.empty?

        uri = URI.parse(source_url.to_s.strip)
        uri.is_a?(URI::HTTPS) && uri.host ? uri : nil
      rescue URI::InvalidURIError
        nil
      end

      def candidate_image_url(tag, base_uri)
        attrs = parse_img_attrs(tag)
        return nil if small_icon?(attrs) || attrs["src"].to_s.empty?

        resolved = URI.join(base_uri.to_s, CGI.unescapeHTML(attrs["src"]))
        return nil unless resolved.is_a?(URI::HTTPS) && resolved.host&.downcase == base_uri.host.downcase
        return nil if resolved.port != 443 || resolved.userinfo

        resolved.to_s
      rescue URI::InvalidURIError
        nil
      end

      def parse_img_attrs(tag)
        tag.scan(ATTR_REGEX).each_with_object({}) do |(key, dq, sq, bare), acc|
          name = key.downcase
          next unless ATTR_NAMES.include?(name)

          acc[name] = dq || sq || bare
        end
      end

      def small_icon?(attrs)
        dims = %w[width height].filter_map do |dim|
          val = attrs[dim]
          Integer(val, 10) if val && /\A\d+\z/.match?(val)
        end
        !dims.empty? && dims.all? { |dim| dim < MIN_IMAGE_DIMENSION }
      end
    end
  end
end
