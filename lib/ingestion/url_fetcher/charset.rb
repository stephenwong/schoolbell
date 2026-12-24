# frozen_string_literal: true

module SchoolBell
  module Ingestion
    class UrlFetcher
      # Turns a page into UTF-8. HtmlExtractor deletes bytes that aren't UTF-8,
      # so a dash in another character set would turn "9–13 March" into "913 March".
      module Charset
        # The names a page may use for its character set.
        ENCODINGS = {
          "utf-8" => Encoding::UTF_8, "utf8" => Encoding::UTF_8,
          "windows-1252" => Encoding::Windows_1252, "cp1252" => Encoding::Windows_1252,
          "windows1252" => Encoding::Windows_1252, "iso-8859-1" => Encoding::Windows_1252,
          "iso8859-1" => Encoding::Windows_1252, "iso88591" => Encoding::Windows_1252,
          "latin1" => Encoding::Windows_1252, "iso-8859" => Encoding::Windows_1252,
          "us-ascii" => Encoding::Windows_1252, "ascii" => Encoding::Windows_1252,
          "utf-16" => Encoding::UTF_16LE, "utf-16le" => Encoding::UTF_16LE,
          "utf-16-le" => Encoding::UTF_16LE, "utf16le" => Encoding::UTF_16LE,
          "utf-16be" => Encoding::UTF_16BE, "utf-16-be" => Encoding::UTF_16BE,
          "utf16be" => Encoding::UTF_16BE
        }.freeze
        BYTE_ORDER_MARKS = {
          Encoding::UTF_8 => "\xEF\xBB\xBF".b.freeze,
          Encoding::UTF_16BE => "\xFE\xFF".b.freeze,
          Encoding::UTF_16LE => "\xFF\xFE".b.freeze
        }.freeze
        HEADER_REGEX = /charset\s*=\s*"?([^";\s]+)"?/i
        META_REGEX = %r{<meta\b[^>]*?\bcharset\s*=\s*["']?\s*([^\s"'>;/]+)}in
        META_SEARCH_BYTES = 4_096

        module_function

        # Looks where browsers do, in the same order: a byte-order mark, the
        # header, then the page itself. A page that names no character set, or an
        # unknown one, keeps its bytes.
        def to_utf8(data, content_type)
          encoding = marked_encoding(data) || named_encoding(content_type.to_s[HEADER_REGEX, 1]) || meta_encoding(data)
          return data if encoding.nil? || encoding == Encoding::UTF_8

          data.b.delete_prefix(BYTE_ORDER_MARKS.fetch(encoding, ""))
              .encode(Encoding::UTF_8, encoding, invalid: :replace, undef: :replace)
        rescue EncodingError, ArgumentError
          data
        end

        def marked_encoding(data)
          binary = data.b
          BYTE_ORDER_MARKS.find { |_encoding, mark| binary.start_with?(mark) }&.first
        end

        def named_encoding(name)
          ENCODINGS[name.to_s.strip.downcase.gsub(/\A["']|["']\z/, "").tr("_", "-")]
        end

        # A page that is already valid UTF-8 needs no conversion, so an old <meta>
        # tag can't garble it. A commented-out one never counts ("<!-->" is a whole
        # comment). A page whose <meta> tag can be read as plain text isn't UTF-16.
        def meta_encoding(data)
          return if data.dup.force_encoding(Encoding::UTF_8).valid_encoding?

          start = data.b.byteslice(0, META_SEARCH_BYTES).gsub(/<!(?=--).*?-->/mn, "")
          encoding = named_encoding(start[META_REGEX, 1])
          encoding unless [Encoding::UTF_16LE, Encoding::UTF_16BE].include?(encoding)
        end
        private_class_method :marked_encoding, :named_encoding, :meta_encoding
      end
      private_constant :Charset
    end
  end
end
