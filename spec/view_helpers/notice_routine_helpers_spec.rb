# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/view_helpers"
require_relative "../support/view_helpers_context"

RSpec.describe SchoolBell::ViewHelpers do
  include_context "view helpers"

  describe "#event_icon_for" do
    it "picks matching Risograph icons for school event categories and falls back cleanly" do
      expect(helper.event_icon_for(title: "Zone Athletics Carnival", section_name: "Sport"))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Stage 2 Zoo Excursion"))
        .to match(%r{\A/images/icons/excursion\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Book Fair Afternoon"))
        .to match(%r{\A/images/icons/book\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Pupil Free Day"))
        .to match(%r{\A/images/icons/holiday\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Canteen Pizza Day"))
        .to match(%r{\A/images/icons/canteen\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "Christmas Carols & Awards"))
        .to match(%r{\A/images/icons/celebration\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "P&C Meeting", section_name: "Community"))
        .to match(%r{\A/images/icons/community\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for(title: "General Reminder"))
        .to match(%r{\A/images/icons/general\.svg\?v=[0-9a-f]{12}\z})
    end

    it "prefers allowlisted category icon and falls back to keyword rules for unknown categories" do
      expect(helper.event_icon_for({ title: "Walkathon", category: "sport" }))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for({ title: "Walkathon", category: "../evil" }))
        .to match(%r{\A/images/icons/general\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for({ title: "Swimming Carnival", category: nil }))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
    end

    it "accepts string-keyed records (#101)" do
      expect(helper.event_icon_for({ "title" => "Walkathon", "category" => "sport" }))
        .to match(%r{\A/images/icons/sport\.svg\?v=[0-9a-f]{12}\z})
      expect(helper.event_icon_for({ "title" => "Zoo Excursion", "section_name" => "" }))
        .to match(%r{\A/images/icons/excursion\.svg\?v=[0-9a-f]{12}\z})
    end
  end

  describe "#page_title" do
    def title_for(path)
      helper.request = Struct.new(:path).new(path)
      helper.page_title
    end

    it "names the section with the longest segment winning, plain SchoolBell otherwise" do
      expect(title_for("/demo/routines")).to eq("Routines · SchoolBell")
      expect(title_for("/events")).to eq("Events · SchoolBell")
      expect(title_for("/settings")).to eq("Settings · SchoolBell")
      expect(title_for("/auth/login")).to eq("SchoolBell")
    end
  end
end
