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
      expect(presenter.event_icon_path(title: "Zone Trials", section_name: "Sport"))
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

    it "matches whole words, not letters inside a longer one" do
      { "Parent information night on Zoom" => "community", "Campus tour for new families" => "general",
        "Busy Bees gardening" => "general", "New bell system starts" => "general", "Massive raffle draw" => "general",
        "Parent-teacher interviews: bookings open" => "community", "Transport survey" => "general",
        "Eastern Region debating" => "general", "Pupil-free day" => "holiday",
        "Assemble at the front gate" => "general", "Passport photos" => "general",
        "Facebook page moves" => "general", "Whoosh! A wind show" => "general",
        "Galaxy night" => "general", "Spreading kindness" => "general" }.each do |title, icon|
        expect(presenter.event_icon_path(title: title)).to eq("/images/icons/#{icon}.svg"), title
      end
    end

    it "still matches plurals and other endings" do
      { "Swimming lessons" => "sport", "Zoos and museums" => "excursion", "Year 6 Camps" => "excursion",
        "Camping weekend" => "excursion", "Buses leave at 9" => "excursion", "Bookfair" => "book",
        "Book Week" => "book", "STEM day" => "book", "Easter hat parade" => "celebration",
        "Carols night" => "celebration", "School Mass" => "celebration", "Assemblies resume" => "celebration",
        "OOSH bookings close" => "holiday", "Reading groups" => "book",
        "Volunteers needed" => "community" }.each do |title, icon|
        expect(presenter.event_icon_path(title: title)).to eq("/images/icons/#{icon}.svg"), title
      end
    end

    it "still matches a longer word that means the same thing" do
      { "Grandparents Day" => "community", "Stepparents welcome" => "community", "Multisport day" => "sport",
        "Winter galas" => "sport", "Yearbook orders due" => "book", "Chromebook return" => "book",
        "Family campout" => "excursion", "Campers return" => "excursion", "Minibus to the farm" => "excursion",
        "Carolling at the shops" => "celebration", "Weekday Masses" => "celebration" }.each do |title, icon|
        expect(presenter.event_icon_path(title: title)).to eq("/images/icons/#{icon}.svg"), title
      end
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
