# frozen_string_literal: true

require "digest"
require "strscan"

module SchoolBell
  module Ingestion
    class PdfValidationError < StandardError; end

    class PdfValidator
      MAX_BYTES = 10 * 1024 * 1024
      MAX_PAGES = 50
      PDF_HEADER = "%PDF-"
      PDF_TRAILER = "%%EOF"
      TRAILER_WINDOW = 1024
      COUNT_PATTERN = %r{/Count\s+(\d+)}
      PAGE_PATTERN = %r{/Type\s*/Page(?![a-zA-Z])}

      def validate!(raw_bytes)
        data = normalize_and_check_bounds(raw_bytes)
        validate_markers!(data)
        page_count = scan_page_count(data)

        {
          sha256: Digest::SHA256.hexdigest(data),
          page_count: page_count,
          byte_size: data.bytesize
        }
      end

      private

      def normalize_and_check_bounds(raw_bytes)
        raise PdfValidationError, "PDF content cannot be empty" if raw_bytes.nil? || raw_bytes.empty?

        data = raw_bytes.b
        raise PdfValidationError, "PDF exceeds #{MAX_BYTES} byte limit" if data.bytesize > MAX_BYTES

        data
      end

      def validate_markers!(data)
        raise PdfValidationError, "Missing %PDF- magic header" unless data.start_with?(PDF_HEADER.b)

        tail_start = [data.bytesize - TRAILER_WINDOW, 0].max
        tail = data.byteslice(tail_start, TRAILER_WINDOW)
        raise PdfValidationError, "Missing %%EOF trailer" unless tail.include?(PDF_TRAILER.b)
      end

      def scan_page_count(data)
        max_count = scan_max_count_token(data)
        page_tokens = scan_page_tokens(data)
        page_count = [max_count, page_tokens].max

        raise PdfValidationError, "PDF contains no pages" if page_count <= 0

        page_count
      end

      def scan_max_count_token(data)
        scanner = StringScanner.new(data)
        max_count = 0

        while scanner.scan_until(COUNT_PATTERN)
          count = Integer(scanner[1], 10)
          raise PdfValidationError, "PDF exceeds maximum of #{MAX_PAGES} pages" if count > MAX_PAGES

          max_count = count if count > max_count
        end

        max_count
      end

      def scan_page_tokens(data)
        scanner = StringScanner.new(data)
        pages = 0

        while scanner.scan_until(PAGE_PATTERN)
          pages += 1
          raise PdfValidationError, "PDF exceeds maximum of #{MAX_PAGES} pages" if pages > MAX_PAGES
        end

        pages
      end
    end
  end
end
