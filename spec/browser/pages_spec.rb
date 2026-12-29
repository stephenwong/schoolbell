# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Pages in a real browser" do
  include_context "with a real browser"

  let(:newsletter_sha) { "c" * 64 }

  before do
    # A Tuesday in term, because This week leaves routines out in the holidays.
    allow(Date).to receive(:today).and_return(Date.new(2026, 11, 3))
    allow(Time).to receive(:now).and_return(Time.new(2026, 11, 3, 9))
    # Consecutive days, so the tiles cover all seven weekday names.
    7.times do |i|
      seed_notice((i + 1).to_s * 64, title: "Event number #{i + 1}", start_date: (Date.today + 5 + i).iso8601,
                                     newsletter_sha256: newsletter_sha)
    end
    seed_notice("8" * 64, title: "Swimming Carnival", start_date: (Date.today + 5).iso8601, status: "skipped")
    # A to-do with each reminder button, one overdue and one done (BL-003).
    deps[:repo].upsert_notice("1" * 64, action_required: "Return the permission note and pay online")
    deps[:repo].upsert_notice("2" * 64, action_required: true, deadline: (Date.today + 3).iso8601)
    deps[:repo].keep_notice_reminder_link("2" * 64, event_id: "r1", date: Date.today.iso8601, text: "old")
    seed_notice("f" * 64, title: "Medical forms due", start_date: (Date.today - 2).iso8601, action_required: true)
    deps[:repo].upsert_notice("3" * 64, action_required: true)
    deps[:repo].set_notice_to_do_done("3" * 64, Time.now.utc)
    seed_routine("a" * 64, newsletter_sha256: newsletter_sha, end_date: (Date.today + 60).iso8601)
    # One card for each way a routine repeats, and one that asks for its week (BL-008).
    patterns = [{ repeats: "monthly", month_week: 1 }, { repeats: "monthly", month_week: -1 }, { repeats: "monthly" },
                { repeats: "fortnightly", fortnight_from: "2026-11-02" }, { repeats: "fortnightly" }]
    patterns.each_with_index do |fields, i|
      seed_routine("c#{i}" * 32, title: "Chess club", start_date: Date.today.iso8601,
                                 end_date: (Date.today + 60).iso8601, **fields)
    end
    deps[:repo].save_newsletter(newsletter_sha, source_url: "https://school.example.edu.au/enews?nid=1", status: "ok",
                                                newsletter_title: "Term 4 Week 10 Newsletter",
                                                newsletter_date: Date.today.iso8601)
    # Something for the family's words to hide on each page (BL-043).
    deps[:repo].save_hidden_words(["Mass", "association meeting"], ["graduation"])
    seed_notice("9" * 64, title: "End of Year Mass", start_date: (Date.today + 6).iso8601,
                          newsletter_sha256: "d" * 64)
    seed_routine("b" * 64, title: "Choir for Mass", newsletter_sha256: "d" * 64, end_date: (Date.today + 60).iso8601)
    deps[:repo].save_newsletter("d" * 64, source_url: "https://school.example.edu.au/enews?nid=2", status: "ok",
                                          newsletter_title: "Parish News")
    sign_in
  end

  it "hides events as soon as a word is saved, and lists them in Settings (BL-043)", :aggregate_failures do
    page.visit "/settings"
    page.fill_in "Hidden words", with: "Mass\nSwimming"
    page.click_button "Save Words"
    page.visit "/events"
    expect(page).to have_no_css(".notice-title", text: "Swimming Carnival", visible: :all)
    page.click_link "2 hidden by your filters"
    expect(page).to have_css("#hidden-now li", text: "Swimming Carnival")
    expect(page).to have_css("#hidden-now li", text: "End of Year Mass")
  end

  # What each page must show, so the checks below cannot pass on missing content.
  cards = %w[.date-tile .notice-title]
  newsletters = %w[.nl-tile .nl-title]
  { "/week" => %w[.week-row .week-to-do-form], "/events" => cards, "/routines" => cards,
    "/newsletters" => newsletters, "/settings" => %w[.children-form],
    "/demo/week" => %w[.demo-banner .week-row .week-to-do-form], "/demo" => cards,
    "/demo/routines" => cards, "/demo/newsletters" => newsletters }.each do |path, content|
    it "renders #{path} cleanly at every width", :aggregate_failures do
      name = path.delete_prefix("/").tr("/", "-")
      viewport(:phone)
      page.visit path
      expect(page.status_code).to eq(200)
      check_every_width = lambda do |suffix|
        BrowserHarness::VIEWPORTS.each_key do |size|
          viewport(size)
          screenshot("#{name}-#{size}#{suffix}")
          expect(content.reject { |css| page.has_css?(css) }).to eq([]), "content missing at #{size} width#{suffix}"
          expect(layout_problems).to eq([]), "layout at #{size} width#{suffix}: #{layout_problems}"
        end
      end
      check_every_width.call("")

      open_everything
      check_every_width.call("-open")
      expect(failed_requests).to eq([])
      viewport(:phone)
      expect(axe_violations).to eq([])
    end
  end
end
