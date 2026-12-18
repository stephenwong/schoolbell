# frozen_string_literal: true

require "digest"

module SchoolBell
  module Calendar
    class Deduper
      def self.fingerprint(event)
        data = event || {}
        title = fetch(data, :title).to_s.downcase.strip
        start_date = fetch(data, :start_date).to_s.strip
        start_time = fetch(data, :start_time).to_s.strip
        location = fetch(data, :location).to_s.downcase.strip
        years = Array(fetch(data, :year_groups)).map { |y| y.to_s.downcase.strip }.sort.join(",")

        canonical = [title, start_date, start_time, location, years].join("|")
        Digest::SHA256.hexdigest(canonical)
      end

      def self.fetch(data, key)
        data.fetch(key) { data[key.to_s] }
      end
      private_class_method :fetch
    end
  end
end
