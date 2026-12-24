# frozen_string_literal: true

require "cgi"
require "uri"

module SchoolBell
  module Ingestion
    class CandidateImageExtractor
      # How many addresses to look through. ImagePicker sends at most six of them.
      MAX_CANDIDATES = 20
      MIN_IMAGE_DIMENSION = 250

      # The rest of a tag, up to the ">" that ends it. As in a browser, a quote
      # mark counts only after "=", so a stray one doesn't swallow the page.
      REST_OF_TAG = /(?:=\s*"[^"]*"|=\s*'[^']*'|[^>])*>/
      # Only the tag names ignore case. Ignoring it for the whole pattern takes
      # over 40 times the memory on a photo pasted into the page.
      IMAGE_OR_CONTAINER_REGEX = %r{
        <(?:(?<image>(?i:img))|(?<closing>/?)(?<name>(?i:header|footer|nav|div|section)))(?=[\s/>])#{REST_OF_TAG}
      }x
      ALWAYS_EXCLUDED = %w[header footer nav].freeze
      # A class such as "has-sponsors" describes the whole page, not a sponsor box.
      EXCLUDED_CLASS_REGEX = /
        class=["'][^"']*(?<!has-|no-|with-|without-)(?:ug-gallery|unitegallery|swiper|sponsor|advert)[^"']*["']
      /ix
      # Anything longer is a photo pasted into the page, not the address of one.
      # Reading a large one as an address takes more memory than the server has.
      MAX_ADDRESS_LENGTH = 4_096
      ATTR_REGEX = /([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/
      # Scripts that load an image only when it is scrolled to keep its address
      # in one of the "data-" attributes. A photo gallery marks its photos with data-image.
      ADDRESS_ATTRS = %w[src data-src data-lazy-src].freeze
      # Such an image often has a placeholder file in src. loading="lazy" is the
      # browser's own way, and keeps the real address in src.
      LOADS_LATER_REGEX = /(?<!loading=)(?<!loading=["'])lazy/i
      GALLERY_PHOTO_ATTR = "data-image"
      ATTR_NAMES = [*ADDRESS_ATTRS, GALLERY_PHOTO_ATTR, "width", "height", "href"].freeze
      # What browsers accept in an address but URI doesn't, such as a space.
      UNESCAPED_REGEX = %r{%(?!\h\h)|[^\w\-.~:/?#@!$&'()*+,;=%]}n

      # `base_tag` is the page's <base>, if it has one. Reading the text matters
      # more, so taking too long here isn't an error.
      def extract_candidate_images(stripped_html, source_url, base_tag: nil)
        page_uri = parse_base_uri(source_url)
        return [] unless page_uri

        base_uri = images_start_from(page_uri, base_tag)
        tags = newsletter_images(stripped_html).uniq
        tags.lazy.filter_map { |tag| candidate_image_url(tag, base_uri, page_uri) }.uniq.first(MAX_CANDIDATES)
      rescue Regexp::TimeoutError
        []
      end

      private

      # The <img> tags outside menus, sponsors and galleries. Each opening tag is
      # paired with its own closing tag, so a nested box doesn't end one early.
      def newsletter_images(html)
        images = []
        open_tags = Hash.new { |tags, name| tags[name] = [] }
        html.scan(IMAGE_OR_CONTAINER_REGEX) do
          tag = Regexp.last_match
          next images << tag[0] if tag[:image]

          name = tag[:name].downcase
          if tag[:closing].empty?
            open_tags[name] << [tag.byteoffset(0).first, (images.size if excluded_container?(name, tag[0]))]
          else
            opened_at, count_before = open_tags[name].pop
            next unless count_before

            images.slice!(count_before..)
            # A box left open inside this one ends with it.
            open_tags.each_value { |boxes| boxes.pop while boxes.any? && boxes.last.first > opened_at }
          end
        end
        images
      end

      def excluded_container?(name, tag)
        ALWAYS_EXCLUDED.include?(name) || EXCLUDED_CLASS_REGEX.match?(tag)
      end

      def parse_base_uri(source_url)
        return nil if source_url.nil? || source_url.to_s.strip.empty?

        https_uri(URI.parse(source_url.to_s.strip))
      rescue URI::InvalidURIError
        nil
      end

      def images_start_from(page_uri, base_tag)
        href = parse_attrs(base_tag.to_s)["href"].to_s.strip
        (https_uri(join_address(page_uri, href)) unless href.empty?) || page_uri
      rescue URI::Error
        page_uri
      end

      # On an https page a browser loads an http image over https, so the app does too.
      def join_address(base_uri, address)
        joined = URI.join(base_uri.to_s, escape_address(CGI.unescapeHTML(address)))
        joined.scheme == "http" ? URI.parse(joined.to_s.sub("http:", "https:")) : joined
      end

      # Wherever its address starts from, an image must be on the page's own site.
      def candidate_image_url(tag, base_uri, page_uri)
        attrs = parse_attrs(tag)
        address = image_address(attrs, LOADS_LATER_REGEX.match?(tag) ? ADDRESS_ATTRS.rotate : ADDRESS_ATTRS)
        return nil if small_icon?(attrs) || attrs.key?(GALLERY_PHOTO_ATTR) || address.empty?

        resolved = join_address(base_uri, address)
        return nil unless https_uri(resolved) && resolved.host.downcase == page_uri.host.downcase
        return nil if resolved.port != 443 || resolved.userinfo

        resolved.to_s
      rescue URI::Error
        nil
      end

      # Not a photo or placeholder pasted into the page itself.
      def image_address(attrs, names)
        attrs.values_at(*names).map { |value| value.to_s.strip }.find do |address|
          !address.empty? && !address.match?(/\Adata:/i) && address.length <= MAX_ADDRESS_LENGTH
        end.to_s
      end

      def escape_address(address)
        address.b.gsub(UNESCAPED_REGEX) { |byte| format("%%%02X", byte.ord) }
      end

      def https_uri(uri)
        uri.is_a?(URI::HTTPS) && uri.host ? uri : nil
      end

      def parse_attrs(tag)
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
