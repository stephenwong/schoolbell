# frozen_string_literal: true

require "digest"
require "uri"

module SchoolBell
  module Security
    module StaticAssets
      PUBLIC_DIR = File.expand_path("../../public", __dir__)

      DIGESTS = if Dir.exist?(PUBLIC_DIR)
                  Dir.glob(File.join(PUBLIC_DIR, "**", "*")).each_with_object({}) do |entry, map|
                    next if File.symlink?(entry)
                    next unless File.file?(entry)

                    path = "/#{entry.delete_prefix("#{PUBLIC_DIR}/")}"
                    map[path] = Digest::SHA256.file(entry).hexdigest[0, 12]
                  end.freeze
                else
                  {}.freeze
                end

      PATHS = DIGESTS.keys.to_set.freeze

      def self.include?(path)
        PATHS.include?(path.to_s)
      end

      def self.canonical_path(path)
        decoded = URI::RFC2396_PARSER.unescape(path.to_s)
        return nil if decoded.include?("\0")

        segments = []
        decoded.split("/").each do |seg|
          next if seg.empty? || seg == "."

          if seg == ".."
            segments.pop
          else
            segments << seg
          end
        end
        "/#{segments.join("/")}"
      rescue ArgumentError
        nil
      end

      def self.serve_path?(path)
        canonical = canonical_path(path)
        !canonical.nil? && include?(canonical)
      end

      def self.versioned_path(path)
        key = path.to_s
        digest = DIGESTS[key]
        digest ? "#{key}?v=#{digest}" : key
      end
    end
  end
end
