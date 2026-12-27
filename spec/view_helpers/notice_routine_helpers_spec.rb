# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/view_helpers"
require_relative "../support/view_helpers_context"

RSpec.describe SchoolBell::ViewHelpers do
  include_context "view helpers"

  describe "#event_icon_for" do
    it "adds the version to the icon path" do
      expect(helper.event_icon_for(title: "Zoo Excursion"))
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
      expect(title_for("/week")).to eq("This week · SchoolBell")
      expect(title_for("/demo/week")).to eq("This week · SchoolBell")
      expect(title_for("/settings")).to eq("Settings · SchoolBell")
      expect(title_for("/auth/login")).to eq("SchoolBell")
    end
  end
end
