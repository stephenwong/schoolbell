# frozen_string_literal: true

require "digest"
require "spec_helper"
require_relative "../../lib/ingestion/pdf_validator"

RSpec.describe SchoolBell::Ingestion::PdfValidator do
  let(:validator) { described_class.new }

  def build_pdf(pages: 2, include_count: true, trailer: "%%EOF", header: "%PDF-1.4\n", extra_body: "")
    count_entry = include_count ? "<< /Type /Pages /Count #{pages} >>\n" : ""
    page_objs = (1..pages).map { |i| "#{i} 0 obj\n<< /Type /Page >>\nendobj\n" }.join
    "#{header}#{count_entry}#{page_objs}#{extra_body}#{trailer}\n"
  end

  describe "#validate!" do
    it "validates a well-formed PDF and returns sha256, page_count, and byte_size" do
      pdf = build_pdf(pages: 3)
      result = validator.validate!(pdf)

      expect(result).to eq(
        sha256: Digest::SHA256.hexdigest(pdf),
        page_count: 3,
        byte_size: pdf.bytesize
      )
    end

    it "validates a PDF that has /Type /Page tokens without /Count" do
      pdf = build_pdf(pages: 2, include_count: false)
      result = validator.validate!(pdf)

      expect(result[:page_count]).to eq(2)
    end

    it "validates a PDF that has /Count without individual /Type /Page tokens" do
      pdf = "%PDF-1.4\n<< /Type /Pages /Count 4 >>\n%%EOF\n"
      result = validator.validate!(pdf)

      expect(result[:page_count]).to eq(4)
    end

    it "uses the highest /Count when nested /Pages trees are present" do
      pdf = "%PDF-1.4\n<< /Type /Pages /Count 5 >>\n<< /Type /Pages /Count 2 >>\n%%EOF\n"
      expect(validator.validate!(pdf)[:page_count]).to eq(5)
    end

    it "rejects nil or empty input" do
      expect { validator.validate!(nil) }.to raise_error(SchoolBell::Ingestion::PdfValidationError)
      expect { validator.validate!("") }.to raise_error(SchoolBell::Ingestion::PdfValidationError)
    end

    it "rejects PDFs exceeding 10 MiB" do
      oversized = "%PDF-1.4\n#{"A" * (10 * 1024 * 1024)}\n%%EOF"
      expect { validator.validate!(oversized) }
        .to raise_error(SchoolBell::Ingestion::PdfValidationError, /size|10/i)
    end

    it "rejects files missing %PDF- magic header" do
      expect { validator.validate!("NOTAPDF\n<< /Type /Page >>\n%%EOF") }
        .to raise_error(SchoolBell::Ingestion::PdfValidationError, /header|%PDF-/i)
    end

    it "rejects files missing %%EOF trailer" do
      pdf = build_pdf(pages: 1, trailer: "")
      expect { validator.validate!(pdf) }
        .to raise_error(SchoolBell::Ingestion::PdfValidationError, /EOF/i)
    end

    it "rejects PDFs with 0 pages" do
      pdf = "%PDF-1.4\n<< /Type /Catalog >>\n%%EOF"
      expect { validator.validate!(pdf) }
        .to raise_error(SchoolBell::Ingestion::PdfValidationError, /page/i)
    end

    it "rejects PDFs exceeding 50 pages via /Count" do
      pdf = "%PDF-1.4\n<< /Type /Pages /Count 51 >>\n%%EOF"
      expect { validator.validate!(pdf) }
        .to raise_error(SchoolBell::Ingestion::PdfValidationError, /50|page/i)
    end

    it "rejects PDFs exceeding 50 pages via /Type /Page tokens" do
      pdf = build_pdf(pages: 51, include_count: false)
      expect { validator.validate!(pdf) }
        .to raise_error(SchoolBell::Ingestion::PdfValidationError, /50|page/i)
    end

    it "accepts PDFs with exactly 50 pages" do
      pdf = build_pdf(pages: 50)
      expect(validator.validate!(pdf)[:page_count]).to eq(50)
    end

    it "does not decompress FlateDecode streams (immune to PDF bombs)" do
      expect(Zlib::Inflate).not_to receive(:inflate) if defined?(Zlib::Inflate)
      bomb_stream = "<< /Filter /FlateDecode /Length 10 >>\nstream\n\x78\x9c\x00\x00\x00\x00\x01\nendstream\n"
      pdf = build_pdf(pages: 1, extra_body: bomb_stream)

      result = validator.validate!(pdf)
      expect(result[:page_count]).to eq(1)
    end
  end
end
