# frozen_string_literal: true

require "date"
require "time"

module SchoolBell
  module Store
    class FirestoreRestClient
      module ValueCodec
        def encode_fields(attrs)
          attrs.to_h { |key, value| [key.to_s, encode_value(value)] }
        end

        def decode_fields(fields)
          fields.to_h { |key, value| [key.to_sym, decode_value(value)] }
        end

        def encode_value(value)
          case value
          when nil then { "nullValue" => nil }
          when true, false then { "booleanValue" => value }
          when Integer then { "integerValue" => value.to_s }
          when Float then { "doubleValue" => value }
          when Time then { "timestampValue" => format_timestamp(value) }
          when DateTime then { "timestampValue" => format_timestamp(value.to_time) }
          when Array then encode_array(value)
          when Hash then { "mapValue" => { "fields" => encode_fields(value) } }
          else { "stringValue" => value.to_s }
          end
        end

        def decode_value(value)
          return nil unless value.is_a?(Hash)

          key, raw = value.first
          case key
          when "nullValue" then nil
          when "booleanValue", "stringValue" then raw
          when "integerValue" then Integer(raw.to_s)
          when "doubleValue" then decode_double(raw)
          when "timestampValue" then Time.parse(raw.to_s)
          when "arrayValue" then Array(raw["values"]).map { |v| decode_value(v) }
          when "mapValue" then decode_fields(raw["fields"] || {})
          end
        end

        private

        def encode_array(values)
          return { "arrayValue" => {} } if values.empty?

          { "arrayValue" => { "values" => values.map { |v| encode_value(v) } } }
        end

        def decode_double(value)
          return value.to_f if value.is_a?(Numeric)

          Float(value.to_s)
        rescue ArgumentError, TypeError
          nil
        end

        def format_timestamp(time)
          utc = time.getutc
          base = utc.strftime("%Y-%m-%dT%H:%M:%S")
          fraction = format("%09d", utc.nsec).sub(/0+\z/, "")
          fraction.empty? ? "#{base}Z" : "#{base}.#{fraction}Z"
        end
      end
    end
  end
end
