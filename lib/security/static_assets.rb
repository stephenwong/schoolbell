# frozen_string_literal: true

module SchoolBell
  module Security
    module StaticAssets
      PUBLIC_DIR = File.expand_path("../../public", __dir__)

      PATHS = if Dir.exist?(PUBLIC_DIR)
                Dir.glob(File.join(PUBLIC_DIR, "**", "*")).filter_map do |entry|
                  next unless File.file?(entry)

                  "/#{entry.delete_prefix("#{PUBLIC_DIR}/")}"
                end.to_set.freeze
              else
                Set.new.freeze
              end

      def self.include?(path)
        PATHS.include?(path.to_s)
      end
    end
  end
end
