# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Pages in a real browser" do
  include_context "with a real browser"

  let(:newsletter_sha) { "c" * 64 }

  before do
    # Consecutive days, so the tiles cover all seven weekday names.
    7.times do |i|
      seed_notice((i + 1).to_s * 64, title: "Event number #{i + 1}", start_date: (Date.today + 5 + i).iso8601,
                                     newsletter_sha256: newsletter_sha)
    end
    seed_notice("8" * 64, title: "Swimming Carnival", start_date: (Date.today + 5).iso8601, status: "skipped")
    seed_routine("a" * 64, newsletter_sha256: newsletter_sha, end_date: (Date.today + 60).iso8601)
    deps[:repo].save_newsletter(newsletter_sha, source_url: "https://school.example.edu.au/enews?nid=1", status: "ok",
                                                newsletter_title: "Term 4 Week 10 Newsletter",
                                                newsletter_date: Date.today.iso8601)
    sign_in
  end

  # What each page must show, so the checks below cannot pass on missing content.
  cards = %w[.date-tile .notice-title]
  newsletters = %w[.nl-tile .nl-title]
  { "/events" => cards, "/routines" => cards, "/newsletters" => newsletters, "/settings" => %w[.children-form],
    "/demo" => cards, "/demo/routines" => cards, "/demo/newsletters" => newsletters }.each do |path, content|
    BrowserHarness::VIEWPORTS.each_key do |size|
      it "renders #{path} cleanly at #{size} width", :aggregate_failures do
        name = "#{path.delete_prefix("/").tr("/", "-")}-#{size}"
        viewport(size)
        page.visit path
        screenshot(name)
        expect(page.status_code).to eq(200)
        expect(content.reject { |css| page.has_css?(css) }).to eq([])
        expect(layout_problems).to eq([])

        open_everything
        screenshot("#{name}-open")
        expect(layout_problems).to eq([])
        expect(failed_requests).to eq([])
        expect(axe_violations).to eq([]) if size == :phone
      end
    end
  end
end
