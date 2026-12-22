# frozen_string_literal: true

module SchoolBell
  module Calendar
    module FieldLookup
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

      def clean_list(value)
        Array(value).map { |item| scrub_string(item).strip }.reject(&:empty?)
      end

      def scrub_string(value)
        text = value.to_s
        text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
        text.valid_encoding? ? text : text.scrub("")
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
end
