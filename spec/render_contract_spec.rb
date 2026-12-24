# frozen_string_literal: true

require "json"
require "nokogiri"
require "spec_helper"
require_relative "support/fake_deps"

RSpec.describe "Server-rendered UI contracts" do
  include_context "rack app with fake deps"

  it "links every stylesheet and script once, versioned, with the scripts deferred and in order" do
    get "/demo"

    expect(last_response.status).to eq(200)
    body = last_response.body
    config = JSON.parse(body[/<meta name="htmx-config" content='([^']*)'>/, 1])
    expect(config).to eq(
      "includeIndicatorStyles" => false, "allowScriptTags" => false, "allowEval" => false, "selfRequestsOnly" => true,
      "historyCacheSize" => 0, "historyEnabled" => false, "allowNestedOobSwaps" => false
    )

    root = File.expand_path("../public", __dir__)
    on_disk = ->(kind) { Dir.glob("#{kind}/*.#{kind}", base: root).map { |file| "/#{file}" } }
    stylesheets = body.scan(/<link rel="stylesheet" href="([^"?]+)\?v=\h{12}">/).flatten
    scripts = body.scan(%r{<script src="([^"?]+)\?v=\h{12}" defer></script>}).flatten
    expect(stylesheets).to match_array(on_disk.call("css"))
    expect(scripts).to match_array(on_disk.call("js") + ["/htmx.min.js"])
    expect([body.scan('rel="stylesheet"').size, body.scan("<script").size]).to eq([stylesheets.size, scripts.size])
    # The later scripts use these three as they load.
    expect(scripts.first(3)).to eq(["/htmx.min.js", "/js/search.js", "/js/filters.js"])
    expect(scripts.last).to eq("/js/app.js")

    expect(body).to match(%r{<link rel="icon" href="/favicon\.svg\?v=\h{12}" type="image/svg\+xml">})
    expect(body).to match(%r{<link rel="icon" href="/favicon\.ico\?v=\h{12}" sizes="32x32">})
  end

  it "tells a screen reader the date, which the tile hides from it" do
    sign_in_via_callback(mocks[:oauth])
    next_year = Date.today.year + 1
    seed_notice("a" * 64, start_date: "#{next_year}-03-17")
    seed_notice("b" * 64, start_date: nil)

    page = Nokogiri::HTML5(get("/events").body)
    page.css("[aria-hidden=true]").each(&:remove)
    expect(page.at_css("#notice-#{"a" * 64} .notice-meta").text).to include("17 Mar #{next_year}")
    expect(page.at_css("#notice-#{"b" * 64} .notice-meta").text).to include("Date not set")
  end

  it "leaves the newsletter quote out of the edit form when there isn't one" do
    sign_in_via_callback(mocks[:oauth])
    seed_notice("a" * 64, start_date: "2030-03-17", source_quote: "")

    expect(get("/events").body).not_to include("From newsletter")
  end

  it "limits every date box, so a year typed as 27 is not saved as the year 27" do
    sign_in_via_callback(mocks[:oauth])
    seed_notice("a" * 64, start_date: "2030-02-09")

    date_boxes = ["/events", "/routines"].flat_map { |path| get(path).body.scan(/<input [^>]*type="date"[^>]*>/) }
    expect(date_boxes.size).to eq(5)
    expect(date_boxes).to all(include('min="2000-01-01" max="2099-12-31"'))
  end
end
