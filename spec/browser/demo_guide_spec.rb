# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Collapsing How SchoolBell works on the demo" do
  include_context "with a real browser"

  it "hides and shows the steps at every width", :aggregate_failures do
    viewport(:phone)
    page.visit "/demo"
    expect(page.has_css?(".guide", text: "Add a school newsletter")).to be(true)

    BrowserHarness::VIEWPORTS.each_key do |size|
      viewport(size)
      page.find(".guide-head", text: "Hide").click
      expect(page.has_no_css?(".guide-steps")).to be(true), "steps still shown at #{size} width"
      expect(page.has_css?(".guide-head", text: "How SchoolBell works")).to be(true), "no heading at #{size} width"
      screenshot("demo-guide-collapsed-#{size}")
      expect(layout_problems).to eq([]), "layout at #{size} width: #{layout_problems}"
      expect(axe_violations).to eq([]) if size == :phone

      page.find(".guide-head", text: "Show").send_keys(:enter)
      expect(page.has_css?(".guide-steps")).to be(true), "steps not back at #{size} width"
      expect(page.has_css?(".guide-head", text: "Hide")).to be(true), "no Hide button at #{size} width"
      screenshot("demo-guide-open-#{size}")
    end
  end
end
