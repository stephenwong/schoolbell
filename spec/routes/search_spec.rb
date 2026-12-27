# frozen_string_literal: true

require "spec_helper"
require "nokogiri"
require_relative "../support/fake_deps"

# BL-004: what the server sends for search. How it behaves is covered in
# spec/browser/search_spec.rb.
RSpec.describe "Search markup" do
  include_context "rack app with fake deps"

  def html = Nokogiri::HTML5(last_response.body)
  def search_text(id) = html.at_css("##{id}")["data-search-text"]
  def search_box = html.at_css("input[type=search][data-search-box]")

  describe "signed in" do
    before do
      deps[:repo].save_children([{ name: "Mia", year_group: "Year 3" }])
      sign_in_via_callback(mocks[:oauth])
    end

    it "gives event cards, skipped ones included, their search text" do
      seed_notice("1" * 64, title: "Book Fair", source_quote: "Bring a gold coin", year_groups: ["Year 3"])
      seed_notice("2" * 64, title: "Zoo", location: "City Zoo", status: "skipped", year_groups: ["Year 3"])
      get "/events"

      expect(search_text("notice-#{"1" * 64}")).to include("Book Fair", "Bring a gold coin", "Mia")
      expect(search_text("notice-#{"2" * 64}")).to include("Zoo", "City Zoo", "Mia")
      expect(search_box["aria-label"]).to eq("Search events")
      expect(html.at_css("[data-search-other-page]")["href"]).to eq("/routines")
    end

    it "keeps the search text on a card swapped in by HTMX" do
      seed_notice("1" * 64, title: "Book Fair", year_groups: ["Year 3"])
      csrf = csrf_token_for("/events")
      post_with_csrf("/notices/#{"1" * 64}/skip", csrf: csrf, htmx: true)

      expect(search_text("notice-#{"1" * 64}")).to include("Book Fair", "Mia")
    end

    it "marks the three bulk actions, and only those" do
      seed_notice("1" * 64, title: "Book Fair", start_date: (Date.today + 5).iso8601)
      seed_notice("2" * 64, title: "Zoo", start_date: (Date.today + 6).iso8601)
      get "/events"

      expect(html.css("[data-bulk-action]").map { |item| item.text.strip })
        .to eq(["Clean up duplicates", "Skip remaining", "Clear skipped"])
    end

    it "gives routine cards, skipped ones included, their search text" do
      seed_routine("a" * 64, title: "Library Day", year_groups: ["Year 3"])
      seed_routine("b" * 64, title: "Band", year_groups: ["Year 3"], status: "skipped")
      get "/routines"

      expect(search_text("routine-#{"a" * 64}")).to include("Library Day", "Tuesday", "Mia")
      expect(search_text("routine-#{"b" * 64}")).to include("Band", "Tuesday")
      expect(search_box["aria-label"]).to eq("Search routines")
      expect(html.at_css("[data-search-other-page]")["href"]).to eq("/events")
    end

    it "has no search box when the family has no routines" do
      get "/routines"

      expect(search_box).to be_nil
      expect(html.at_css("[data-routine-list]")).to be_nil
      expect(html.at_css(".empty-state").text).to include("No routines yet")
    end

    it "keeps the box and list when only the year filter hides every routine" do
      seed_routine("a" * 64, title: "Chess club", year_groups: ["Year 1"])
      get "/routines"

      expect(search_box).not_to be_nil
      expect(html.at_css("[data-routine-list]")).not_to be_nil
      expect(html.css("[data-routine-status]")).to be_empty
      expect(html.at_css(".empty-state").text).to include("Some are hidden by your filters.")
    end
  end

  it "has search on both demo pages, linked to each other" do
    get "/demo"
    expect(search_box["aria-label"]).to eq("Search events")
    expect(html.at_css("[data-search-other-page]")["href"]).to eq("/demo/routines")
    expect(html.css("#notice-list .notice-card").map { |card| card["data-search-text"].to_s }).to all(include(" | "))

    get "/demo/routines"
    expect(search_box["aria-label"]).to eq("Search routines")
    expect(html.at_css("[data-search-other-page]")["href"]).to eq("/demo")
  end
end
