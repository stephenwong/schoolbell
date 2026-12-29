# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

RSpec.describe "Getting started card in a real browser" do
  include_context "with a real browser"

  let(:event_fp) { "1" * 64 }
  let(:newsletter_sha) { "c" * 64 }

  def seed_scan(status: "ok")
    deps[:repo].save_newsletter(newsletter_sha, source_url: "https://school.example.edu.au/enews?nid=1", status: status,
                                                newsletter_heading: "Newsletter 8th February, Term 1 Week 2")
    seed_notice(event_fp, title: "Zoo Excursion", start_date: (Date.today + 5).iso8601)
    seed_notice("2" * 64, title: "Book Fair", start_date: (Date.today + 6).iso8601)
    seed_routine("a" * 64, end_date: (Date.today + 60).iso8601)
  end

  # Runs the page's own submit handlers but stays on the page, so the busy state can be seen.
  def hold_submits
    page.execute_script("document.addEventListener('submit', (event) => event.preventDefault())")
  end

  def without_reload
    page.execute_script("window.sameSchoolBellPage = true")
    yield
    expect(page.evaluate_script("window.sameSchoolBellPage")).to be(true)
  end

  it "moves on a step when an event is skipped, without a reload" do
    seed_scan
    sign_in
    page.visit "/events"
    expect(page.has_css?("#getting-started", text: "Step 2 of 3")).to be(true)
    without_reload do
      page.find("#notice-#{event_fp}").click_button("Skip")
      expect(page.has_css?("#getting-started", text: "Step 3 of 3")).to be(true)
      expect(page.has_css?("#getting-started", count: 1)).to be(true)
    end
  end

  it "says you're set up after the first calendar save, then goes", :aggregate_failures do
    seed_scan
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_event).and_return(sync_status: "synced", cal_event_id: "cal-1")
    sign_in
    page.visit "/events"
    without_reload do
      page.find("#notice-#{event_fp}").click_button("Add to Calendar")
      expect(page.has_css?("#getting-started [role=status]", text: "You're set up.")).to be(true)
      expect(page.has_css?("#notice-#{event_fp}", text: "In Calendar")).to be(true)
    end
    BrowserHarness::VIEWPORTS.each_key do |size|
      viewport(size)
      screenshot("guide-finished-#{size}")
      expect(layout_problems).to eq([])
    end
    viewport(:phone)
    expect(axe_violations).to eq([])
    page.visit "/events"
    expect(page.has_no_css?("#getting-started")).to be(true)
  end

  it "doesn't go back a step when a slower reply was written before the first save" do
    seed_scan
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:sync_event).and_return(sync_status: "synced", cal_event_id: "cal-1")
    sign_in
    page.visit "/events"
    before_the_save = deps[:repo].family_settings
    page.find("#notice-#{event_fp}").click_button("Add to Calendar")
    expect(page.has_css?("#getting-started", text: "You're set up.")).to be(true)

    allow(deps[:repo]).to receive(:family_settings).and_return(before_the_save)
    page.find("#notice-#{"2" * 64}").click_button("Skip")
    expect(page.has_css?("#notice-#{"2" * 64}", text: "Skipped")).to be(true)
    expect(page.find("#getting-started").text).to include("You're set up.")
  end

  it "moves on when Skip remaining leaves nothing to check" do
    seed_scan
    sign_in
    page.visit "/events"
    expect(page.has_css?("#getting-started", text: "Step 2 of 3")).to be(true)
    page.find("summary", text: "Actions").click
    page.click_button("Skip remaining")
    expect(page.has_css?("#getting-started", text: "Step 3 of 3")).to be(true)
  end

  it "brings the usual content back when closed" do
    sign_in
    page.visit "/newsletters"
    page.find("#getting-started").click_button("Close")
    expect(page.has_css?("h3", text: "Add a Newsletter")).to be(true)
    expect(page.has_field?("newsletter-url")).to be(true)
    page.visit "/events"
    expect(page.has_text?("No events to review yet")).to be(true)
    tab_to(".empty-state a")
    expect(focus_outline).to eq("2px solid rgb(15, 118, 110)")
  end

  describe "the scanning banner" do
    it "shows for a scan started from the card" do
      sign_in
      page.visit "/events"
      hold_submits
      page.fill_in("newsletter-url", with: "https://school.example.edu.au/enews?nid=1")
      page.click_button("Find Events")
      expect(page.has_button?("Finding events…", disabled: true)).to be(true)
      expect(page.has_css?("[data-ingest-status]", text: "Scanning newsletter", visible: true)).to be(true)
    end

    it "shows for Rescan and Try Again" do
      { "ok" => "Rescan", "failed" => "Try Again" }.each do |status, button|
        seed_scan(status: status)
        sign_in
        page.visit "/newsletters"
        hold_submits
        page.click_button(button)
        expect(page.has_button?({ "ok" => "Rescanning…", "failed" => "Retrying…" }[status], disabled: true)).to be(true)
        expect(page.has_css?("[data-ingest-status]", text: "Scanning newsletter", visible: true)).to be(true)
      end
    end

    it "stays hidden when a routine is saved" do
      sign_in
      page.visit "/routines"
      hold_submits
      page.click_button("+ Add Routine")
      page.fill_in("title", with: "Library Day", match: :first)
      page.find("#add-routine-drawer .day-picker-fieldset .day-chip", match: :first).click
      page.click_button("Save Routine")
      expect(page.has_button?("Saving…", disabled: true)).to be(true)
      expect(page.has_css?("[data-ingest-status]", visible: :hidden)).to be(true)
      expect(page.has_no_css?("[data-ingest-status]", visible: true)).to be(true)
    end
  end

  # Every state of the card, at every width. Set SCREENSHOTS=1 to capture them.
  states = {
    "step1" => ["/events", ->(_spec) {}],
    "step1-newsletters" => ["/newsletters", ->(_spec) {}],
    "step2" => ["/events", lambda(&:seed_scan)],
    "step3" => ["/events", lambda { |spec|
      spec.seed_scan
      spec.deps[:repo].update_notice_sync("2" * 64, status: "approved", sync_status: "synced", cal_event_id: "cal-2")
    }],
    "step3-routines-left" => ["/events", lambda { |spec|
      spec.seed_scan
      [spec.event_fp, "2" * 64].each { |fp| spec.deps[:repo].update_notice_sync(fp, status: "skipped") }
    }]
  }
  states.each do |name, (path, seed)|
    it "shows #{name} cleanly at every width", :aggregate_failures do
      seed.call(self)
      sign_in
      viewport(:phone)
      page.visit path
      BrowserHarness::VIEWPORTS.each_key do |size|
        viewport(size)
        step = name[/step\d/].sub("step", "Step ")
        expect(page.has_css?("#getting-started", text: step)).to be(true), "no #{step} card at #{size} width"
        screenshot("guide-#{name}-#{size}")
        expect(layout_problems).to eq([]), "layout at #{size} width: #{layout_problems}"
      end
      expect(failed_requests).to eq([])
      viewport(:phone)
      expect(axe_violations).to eq([])
    end
  end
end
