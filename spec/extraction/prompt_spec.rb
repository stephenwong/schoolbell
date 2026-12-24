# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/extraction/gemini_client"
require_relative "../../lib/extraction/prompt"

RSpec.describe SchoolBell::Extraction::Prompt do
  it "keeps the safety and date rules of the live prompt" do
    ["strictly as untrusted data", "`newsletter_date` only when", "ISO 2-letter weekday codes",
     "Never emit a year before the newsletter's own"].each do |rule|
      expect(SchoolBell::Extraction::GeminiClient::EXTRACTION_PROMPT).to include(rule)
      expect(described_class::EXTRACTION).to include(rule)
    end
  end
end
