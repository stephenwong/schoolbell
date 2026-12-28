# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"
require_relative "../support/browser"

# BL-044: Skip and Remove from Calendar ask first, then take the entry out.
RSpec.describe "Being asked before an entry leaves Google Calendar" do
  include_context "with a real browser"

  let(:id) { "1" * 64 }
  let(:removed) { [] }
  let(:question) do
    "%s from Google Calendar for everyone who shares it? Anything typed there by hand is lost."
  end

  before do
    link = { cal_event_id: "cal-1", sync_status: "synced" }
    seed_notice(id, title: "Mia's \"Zoo\" Trip", start_date: (Date.today + 5).iso8601, status: "approved", **link)
    seed_notice("2" * 64, title: "Book Fair", start_date: (Date.today + 6).iso8601)
    seed_routine(id, title: "Library Day", year_groups: [], status: "synced", **link)
    stub_refresh_access_token(mocks[:oauth])
    allow(mocks[:sync_service]).to receive(:remove_entry) { |event_id| removed << event_id }
    sign_in
    viewport(:phone)
  end

  def card(kind = "notice") = page.find("##{kind}-#{id}")

  it "changes nothing on No, and removes the entry on Yes" do
    { "notice" => ["/events", "Mia's \"Zoo\" Trip"], "routine" => ["/routines", "Library Day"] }
      .each do |kind, (path, title)|
      removed.clear
      page.visit path
      asked = format(question, "Skip “#{title}” and remove it")
      expect(page.dismiss_confirm { card(kind).click_button("Skip") }).to eq(asked)
      expect(card(kind).has_button?("Skip", disabled: false)).to be(true)
      expect([removed, deps[:repo].public_send("get_#{kind}", id)]).to match([[], include(cal_event_id: "cal-1")])

      page.accept_confirm { card(kind).click_button("Skip") }
      expect(page.has_css?("##{kind}-#{id}.status-skipped")).to be(true)
      expect(removed).to eq(["cal-1"])
      expect(card(kind).has_no_button?("Remove from Calendar")).to be(true)
    end
  end

  # A yes counts only for the button that asked. The other card has since been
  # added by the other parent, so its button has no question.
  it "sends the answer with that one request only" do
    page.visit "/events"
    page.accept_confirm { card.click_button("Skip") }
    expect(page.has_css?("#notice-#{id}.status-skipped")).to be(true)
    deps[:repo].update_notice_sync("2" * 64, status: "approved", cal_event_id: "cal-2", sync_status: "synced")

    page.find("#notice-#{"2" * 64}").click_button("Skip")
    expect(page.has_css?("#notice-#{"2" * 64} .alert-info", text: "wasn't skipped")).to be(true)
    expect(removed).to eq(["cal-1"])
  end

  it "asks again on the skipped card, and shows what Google couldn't do" do
    deps[:repo].update_notice_sync(id, status: "skipped")
    allow(mocks[:sync_service]).to receive(:remove_entry)
      .and_raise(SchoolBell::Calendar::SyncError.new("no", status_code: 500))
    page.visit "/events?tab=skipped"
    asked = page.accept_confirm { card.click_button("Remove from Calendar") }
    expect(asked).to eq(format(question, "Remove “Mia's \"Zoo\" Trip”"))
    expect(card.has_css?(".alert-danger", text: "The entry is still in Google Calendar.")).to be(true)
    expect([layout_problems, axe_violations]).to eq([[], []])
    BrowserHarness::VIEWPORTS.each_key do |size|
      viewport(size)
      screenshot("skipped-in-calendar-#{size}")
    end

    allow(mocks[:sync_service]).to receive(:remove_entry) { |event_id| removed << event_id }
    page.accept_confirm { card.click_button("Remove from Calendar") }
    expect(card.has_button?("Delete")).to be(true)
    expect(removed).to eq(["cal-1"])
  end
end
