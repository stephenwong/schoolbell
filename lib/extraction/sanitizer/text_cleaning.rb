# frozen_string_literal: true

require "uri"

module SchoolBell
  module Extraction
    class Sanitizer
      module SanitizerTextCleaning
        private

        def sanitize_days_of_week(raw_days)
          Array(raw_days).map { |d| d.to_s.strip.upcase }
                         .select { |d| ALLOWED_DAYS.include?(d) }.uniq
        end

        def sanitize_year_groups(raw_groups)
          Array(raw_groups).first(MAX_YEAR_GROUPS)
                           .map { |yg| sanitize_text_unscrubbed(yg, max_len: MAX_YEAR_GROUP_LENGTH) }.reject(&:empty?)
        end

        def optional_text(value, max_len:)
          cleaned = sanitize_text_unscrubbed(value, max_len: max_len)
          cleaned.empty? ? nil : cleaned
        end

        # Inputs on the #sanitize path have already passed scrub_strings at
        # the boundary; value.to_s handles non-String leaves untouched there.
        def sanitize_text_unscrubbed(value, max_len:)
          text = strip_html_tags_unscrubbed(value.to_s.gsub(CONTROL_AND_BIDI_REGEX, ""))
          strip_unallowlisted_urls(text).gsub(/\s+/, " ").strip.slice(0, max_len)
        end

        def strip_html_tags_unscrubbed(text)
          cleaned = text
          cleaned = cleaned.gsub(HTML_TAG_REGEX, "") while HTML_TAG_REGEX.match?(cleaned)
          cleaned.gsub(/[<>]/, "")
        end

        def strip_unallowlisted_urls(text)
          text.gsub(URL_REGEX) do |match|
            allowlisted_url?(match) ? match : ""
          end
        end

        def allowlisted_url?(url_str)
          return false if @allowed_url_hosts.empty?

          candidate = url_str.start_with?("//") ? "https:#{url_str}" : url_str
          candidate = "https://#{candidate}" unless candidate.match?(/\A[a-z][a-z0-9+.-]*:/i)
          uri = URI.parse(candidate)
          uri.is_a?(URI::HTTPS) && @allowed_url_hosts.include?(uri.host&.downcase)
        rescue URI::InvalidURIError
          false
        end
      end
    end
  end
end
