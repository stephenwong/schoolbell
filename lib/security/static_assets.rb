# frozen_string_literal: true

require "digest"
require "uri"

module SchoolBell
  module Security
    module StaticAssets
      PUBLIC_DIR = File.expand_path("../../public", __dir__)

      def self.build_digests(dir = PUBLIC_DIR)
        return {} unless Dir.exist?(dir)

        base = File.expand_path(dir.to_s)
        Dir.glob(File.join(base, "**", "*")).each_with_object({}) do |entry, map|
          next if File.symlink?(entry)
          next unless File.file?(entry)

          path = "/#{entry.delete_prefix("#{base}/")}"
          map[path] = Digest::SHA256.file(entry).hexdigest[0, 12]
        end
      end

      DIGESTS = build_digests.freeze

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

      # Exact lookup first, then canonicalised lookup, then the original
      # path unchanged. No production caller passes a non-canonical path
      # (all callers use canonical literals such as "/js/app.js"), so the
      # canonical fallback is currently unreachable in production; strict
      # mode is opt-in and has no production caller either.
      def self.versioned_path(path, strict: false)
        key = path.to_s
        digest = DIGESTS[key]
        return "#{key}?v=#{digest}" if digest

        canonical = canonical_path(key)
        if canonical
          digest = DIGESTS[canonical]
          return "#{canonical}?v=#{digest}" if digest
        end

        raise KeyError, "unknown static asset: #{key.inspect}" if strict

        key
      end
    end
  end
end
