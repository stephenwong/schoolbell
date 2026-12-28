# frozen_string_literal: true

require_relative "text_scrub"

module SchoolBell
  module FieldLookup
    ADDED_STATUSES = %w[approved synced].freeze

    module_function

    # Scrub at this boundary so legacy/out-of-band stored values with
    # invalid UTF-8 cannot crash downstream normalization, fingerprinting,
    # tokenization, or JSON serialization (finding #18).
    def field(data, key)
      return nil unless data

      # Prefer an exact symbol/string key; fall through to the string key only when absent.
      scrub_value(data.fetch(key) { data[key.to_s] })
    end

    def non_empty_str(data, key)
      val = field(data, key).to_s.strip
      val.empty? ? nil : val
    end

    def calendar_linked?(record)
      record[:cal_event_id].to_s.strip != "" && record[:sync_status].to_s != "detached"
    end

    # Where This week says an item is. A demo item has no calendar ID, so this
    # goes by its status.
    def calendar_state(record)
      return :to_review unless ADDED_STATUSES.include?(record[:status].to_s)

      record[:sync_status].to_s == "detached" ? :removed : :added
    end

    # A to-do reminder that is saved as being in Google Calendar (BL-003).
    def reminder?(record)
      !record[:reminder_event_id].to_s.strip.empty?
    end

    # Its own entry, its reminder or both.
    def in_calendar?(record) = calendar_linked?(record) || reminder?(record)

    def clean_list(value)
      Array(value).map { |item| scrub_string(item).strip }.reject(&:empty?)
    end

    def scrub_string(value)
      TextScrub.scrub_string(value)
    end

    def scrub_value(value)
      case value
      when String
        scrub_string(value)
      when Array
        value.map { |item| scrub_value(item) }
      when Hash
        value.each_with_object({}) do |(key, item), acc|
          acc[key.is_a?(String) ? scrub_string(key) : key] = scrub_value(item)
        end
      else
        value
      end
    end
  end
end
