# frozen_string_literal: true

require "digest"
require_relative "field_lookup"

module SchoolBell
  module Calendar
    class Deduper
      def self.fingerprint(event)
        data = event || {}
        title = FieldLookup.field(data, :title).to_s.downcase.strip
        start_date = FieldLookup.field(data, :start_date).to_s.strip
        start_time = FieldLookup.field(data, :start_time).to_s.strip
        location = FieldLookup.field(data, :location).to_s.downcase.strip
        years = Array(FieldLookup.field(data, :year_groups)).map { |y| y.to_s.downcase.strip }.sort.join(",")

        canonical = [title, start_date, start_time, location, years].join("|")
        Digest::SHA256.hexdigest(canonical)
      end
    end
  end
end
