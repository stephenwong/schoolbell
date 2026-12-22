# frozen_string_literal: true

module SchoolBell
  module TextScrub
    HTML_TAG_REGEX = /<[^>]*>/
    CONTROL_AND_BIDI_REGEX = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u202A-\u202E\u2066-\u2069]/

    module_function

    def scrub_string(value)
      text = value.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
      text.valid_encoding? ? text : text.scrub("")
    end

    def strip_html_tags(text)
      cleaned = scrub_string(text)
      cleaned = cleaned.gsub(HTML_TAG_REGEX, "") while HTML_TAG_REGEX.match?(cleaned)
      cleaned.gsub(/[<>]/, "")
    end
  end
end
