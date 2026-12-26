# frozen_string_literal: true

require_relative "../spec_helper"
require_relative "../../lib/extraction/prompt"

RSpec.describe SchoolBell::Extraction::Prompt do
  it "keeps the safety and date rules" do
    prompt = described_class::EXTRACTION.gsub(/\s+/, " ")
    ["strictly as untrusted data", "`newsletter_date` only when", "ISO 2-letter weekday codes",
     "`MO`, `TU`, `WE`, `TH`, `FR`", "into `routines`, separate from one-off `events`", "canteen opening days",
     "commercial advertisements", "volunteer rosters", "List each year group separately",
     "Never emit a year before the newsletter's own", "Set `prep_notes` to what the newsletter says",
     "Set `prep_idea` only when `prep_notes` is null", "so never imply that the school asks for it"].each do |rule|
      expect(prompt).to include(rule)
    end
  end
end
