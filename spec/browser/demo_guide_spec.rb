# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Collapsing How SchoolBell works on the demo" do
  include_context "with a real browser"

  BrowserHarness::VIEWPORTS.each_key do |size|
    it "hides and shows the steps at #{size} width", :aggregate_failures do
      viewport(size)
      page.visit "/demo"
      expect(page.has_css?(".guide", text: "Add a school newsletter")).to be(true)

      page.find(".guide-head", text: "Hide").click
      expect(page.has_no_css?(".guide-steps")).to be(true)
      expect(page.has_css?(".guide-head", text: "How SchoolBell works")).to be(true)
      screenshot("demo-guide-collapsed-#{size}")
      expect(layout_problems).to eq([])
      expect(axe_violations).to eq([]) if size == :phone

      page.find(".guide-head", text: "Show").send_keys(:enter)
      expect(page.has_css?(".guide-steps")).to be(true)
      expect(page.has_css?(".guide-head", text: "Hide")).to be(true)
      screenshot("demo-guide-open-#{size}")
    end
  end
end
