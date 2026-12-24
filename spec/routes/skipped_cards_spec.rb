# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "Skipped event and routine cards" do
  include_context "rack app with fake deps"

  let(:id) { "a" * 64 }

  before do
    sign_in_via_callback(mocks[:oauth])
    seed_notice(id, title: "Sports Carnival", start_date: (Date.today + 7).iso8601)
    seed_routine(id, title: "Library Day", year_groups: [], days_of_week: ["TU"])
  end

  def press(action, path)
    post_with_csrf("#{path}/#{id}/#{action}", csrf: csrf, htmx: true)
    last_response.body
  end

  it "say when the item is still in Google Calendar, because skipping leaves it there" do
    note = "Still in Google Calendar"
    expect(press("skip", "/notices")).not_to include(note)
    expect(press("skip", "/routines")).not_to include(note)

    deps[:repo].update_notice_sync(id, status: "approved", cal_event_id: "cal-1", sync_status: "synced")
    deps[:repo].update_routine_sync(id, status: "synced", cal_event_id: "cal-2", sync_status: "synced")
    expect(press("skip", "/notices")).to include(note)
    expect(press("skip", "/routines")).to include(note)

    deps[:repo].update_notice_sync(id, sync_status: "detached")
    expect(press("skip", "/notices")).not_to include(note)
  end

  it "say why adding failed when the other parent has skipped the item since the page opened" do
    allow(mocks[:oauth]).to receive(:refresh_access_token).and_raise(SchoolBell::Auth::InvalidGrantError, "expired")
    { "/notices" => "approve", "/routines" => "sync" }.each do |path, action|
      press("skip", path)

      expect(press(action, path)).to include("Google Calendar authorization expired", "Reconnect Google Calendar")
      expect(last_response.body).to include("status-skipped")
    end
  end
end
