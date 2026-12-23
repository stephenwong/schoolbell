# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/dedup/decision_enricher"
require_relative "../../lib/view_helpers"
require_relative "../support/view_helpers_context"

RSpec.describe SchoolBell::ViewHelpers::IconPresenter do
  it "has an icon for exactly the categories the AI can choose" do
    expect(described_class::EVENT_CATEGORY_ICONS.keys).to match_array(SchoolBell::Dedup::DecisionEnricher::EVENT_CATEGORIES.keys)
  end

  include_context "view helpers"

  subject(:presenter) { described_class }

  describe ".event_icon_path" do
    it "returns the raw (unversioned) icon path for title/section matches and the general fallback" do
      expect(presenter.event_icon_path(title: "Zone Athletics Carnival", section_name: "Sport"))
        .to eq("/images/icons/sport.svg")
      expect(presenter.event_icon_path(title: "Stage 2 Zoo Excursion")).to eq("/images/icons/excursion.svg")
      expect(presenter.event_icon_path(title: "Book Fair Afternoon")).to eq("/images/icons/book.svg")
      expect(presenter.event_icon_path(title: "Pupil Free Day")).to eq("/images/icons/holiday.svg")
      expect(presenter.event_icon_path(title: "Canteen Pizza Day")).to eq("/images/icons/canteen.svg")
      expect(presenter.event_icon_path(title: "Christmas Carols & Awards")).to eq("/images/icons/celebration.svg")
      expect(presenter.event_icon_path(title: "P&C Meeting", section_name: "Community"))
        .to eq("/images/icons/community.svg")
      expect(presenter.event_icon_path(title: "General Reminder")).to eq("/images/icons/general.svg")
    end

    it "prefers allowlisted category icon and falls back to keyword rules for unknown categories" do
      expect(presenter.event_icon_path({ title: "Walkathon", category: "sport" })).to eq("/images/icons/sport.svg")
      expect(presenter.event_icon_path({ title: "Walkathon", category: "../evil" })).to eq("/images/icons/general.svg")
      expect(presenter.event_icon_path({ title: "Swimming Carnival", category: nil })).to eq("/images/icons/sport.svg")
    end

    it "accepts string-keyed records (#101)" do
      expect(presenter.event_icon_path({ "title" => "Walkathon", "category" => "sport" }))
        .to eq("/images/icons/sport.svg")
      expect(presenter.event_icon_path({ "title" => "Zoo Excursion", "section_name" => "" }))
        .to eq("/images/icons/excursion.svg")
    end
  end
end
