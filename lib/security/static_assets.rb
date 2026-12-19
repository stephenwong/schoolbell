# frozen_string_literal: true

require "digest"

module SchoolBell
  module Security
    module StaticAssets
      PUBLIC_DIR = File.expand_path("../../public", __dir__)

      DIGESTS = if Dir.exist?(PUBLIC_DIR)
                  Dir.glob(File.join(PUBLIC_DIR, "**", "*")).each_with_object({}) do |entry, map|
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

      def self.versioned_path(path)
        key = path.to_s
        digest = DIGESTS[key]
        digest ? "#{key}?v=#{digest}" : key
      end
    end
  end
end
