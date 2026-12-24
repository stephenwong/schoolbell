# frozen_string_literal: true

module SchoolBell
  module Ingestion
    # Reads the width and height that a JPEG, PNG or WebP file states about itself,
    # without opening the picture. Nil when the file doesn't say.
    module ImageSize
      PNG_START = "\x89PNG\r\n\x1A\n".b.freeze
      JPEG_START = "\xFF\xD8".b.freeze
      # The JPEG blocks that hold the size: every "start of frame" except the three
      # codes in that range that mean something else.
      JPEG_FRAMES = ([*0xC0..0xCF] - [0xC4, 0xC8, 0xCC]).freeze
      # Blocks with no length after them.
      JPEG_BARE = [0x01, *0xD0..0xD8].freeze

      module_function

      # [width, height]
      def read(data)
        data = data.to_s.b
        size = if data.start_with?(PNG_START) then data.byteslice(16, 8)&.unpack("N2")
               elsif data.start_with?(JPEG_START) then jpeg(data)
               elsif data.start_with?("RIFF") && data.byteslice(8, 4) == "WEBP" then webp(data)
               end
        size if size&.size == 2 && size.all? { |side| side&.positive? }
      end

      def jpeg(data)
        at = 2
        while data.getbyte(at) == 0xFF
          marker = data.getbyte(at + 1)
          return data.byteslice(at + 5, 4)&.unpack("n2")&.reverse if JPEG_FRAMES.include?(marker)

          at += marker == 0xFF ? 1 : 2
          next if marker == 0xFF || JPEG_BARE.include?(marker)

          length = data.byteslice(at, 2)&.unpack1("n")
          return nil unless length && length >= 2

          at += length
        end
      end
      private_class_method :jpeg

      def webp(data)
        body = data.byteslice(20, 10).to_s
        return nil if body.bytesize < 10

        case data.byteslice(12, 4)
        when "VP8 " then body.byteslice(6, 4).unpack("v2").map { |side| side & 0x3FFF }
        when "VP8L"
          bits = body.byteslice(1, 4).unpack1("V")
          [(bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1]
        when "VP8X"
          [4, 7].map { |start| body.byteslice(start, 3).unpack("Cv").then { |low, high| low + (high << 8) + 1 } }
        end
      end
      private_class_method :webp
    end
  end
end
