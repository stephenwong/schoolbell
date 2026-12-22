# frozen_string_literal: true

require "cgi"
require "uri"

module SchoolBell
  module Ingestion
    class CandidateImageExtractor
      MAX_IMAGES = 6
      MIN_IMAGE_DIMENSION = 250

      EXCLUDED_IMAGE_CONTAINER_REGEX = %r{
        <(header|footer|nav)\b[^>]*>.*?</\1> |
        <div\b[^>]*class=["'][^"']*(?:ug-gallery|unitegallery|swiper|sponsor|advert)[^"']*["'][^>]*>.*?</div>
      }imx
      IMG_TAG_REGEX = /<img\b(?:[^>"']|"[^"]*"|'[^']*')*>/i
      ATTR_REGEX = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/
      ATTR_NAMES = %w[src width height].freeze

      def extract_candidate_images(stripped_html, source_url)
        base_uri = parse_base_uri(source_url)
        return [] unless base_uri

        scrubbed = scrub_excluded_image_containers(stripped_html)
        return [] unless scrubbed

        urls = scrubbed.scan(IMG_TAG_REGEX).filter_map { |tag| candidate_image_url(tag, base_uri) }
        urls.uniq.first(MAX_IMAGES)
      end

      private

      def scrub_excluded_image_containers(html)
        html.gsub(EXCLUDED_IMAGE_CONTAINER_REGEX, "")
      rescue Regexp::TimeoutError
        nil
      end

      def parse_base_uri(source_url)
        return nil if source_url.nil? || source_url.to_s.strip.empty?

        https_uri(URI.parse(source_url.to_s.strip))
      rescue URI::InvalidURIError
        nil
      end

      def candidate_image_url(tag, base_uri)
        attrs = parse_img_attrs(tag)
        return nil if small_icon?(attrs) || attrs["src"].to_s.empty?

        resolved = URI.join(base_uri.to_s, CGI.unescapeHTML(attrs["src"]))
        return nil unless https_uri(resolved) && resolved.host.downcase == base_uri.host.downcase
        return nil if resolved.port != 443 || resolved.userinfo

        resolved.to_s
      rescue URI::InvalidURIError
        nil
      end

      def https_uri(uri)
        uri.is_a?(URI::HTTPS) && uri.host ? uri : nil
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
