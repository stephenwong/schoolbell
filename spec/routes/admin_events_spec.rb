# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /events and /notices" do
  include_context "rack app with fake deps"

  it "redirects unauthenticated visitors from /events to /auth/login" do
    get "/events"
    expect(last_response.status).to eq(302)
    expect(last_response.headers["location"]).to end_with("/auth/login")
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
    end

    def seed_notice(fingerprint = "fp-1", **overrides)
      defaults = {
        title: "P&C Meeting", start_date: "2026-06-10", all_day: true,
        status: "pending", sync_status: "unsynced"
      }
      deps[:repo].upsert_notice(fingerprint, defaults.merge(overrides))
    end

    it "edits mutable fields via HTMX without allowing status mass-assignment" do
      seed_notice
      csrf = csrf_token_for("/events")

      post_with_csrf(
        "/notices/fp-1/edit",
        { "title" => "P&C AGM", "start_date" => "2026-06-10", "all_day" => "1", "status" => "approved" },
        csrf: csrf, htmx: true
      )
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("P&amp;C AGM")
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("pending")
    end

    it "redirects on non-HTMX notice edit" do
      seed_notice("fp-non-htmx", title: "Assembly", start_date: "2026-06-12")
      csrf = csrf_token_for("/events")

      post_with_csrf(
        "/notices/fp-non-htmx/edit",
        { "title" => "School Assembly", "start_date" => "2026-06-12", "all_day" => "1" },
        csrf: csrf
      )
      expect(last_response.status).to eq(302)
    end

    it "approves a notice and syncs it to Google Calendar" do
      seed_notice
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      expect(mocks[:sync_service]).to receive(:sync_event)
        .and_return(sync_status: "synced", cal_event_id: "gcal-1")

      post_with_csrf("/notices/fp-1/approve", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-1")
    end

    it "marks a notice detached when Google Calendar returns 404 on approve" do
      seed_notice(status: "approved", sync_status: "synced", cal_event_id: "gcal-1")
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      expect(mocks[:sync_service]).to receive(:sync_event)
        .and_return(sync_status: "detached", cal_event_id: "gcal-1")

      post_with_csrf("/notices/fp-1/approve", csrf: csrf, htmx: true)
      expect(last_response.body).to include("Add back to Calendar")
    end

    it "recreates a detached notice with cal_event_id cleared" do
      seed_notice(status: "approved", sync_status: "detached", cal_event_id: "gcal-1")
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      expect(mocks[:sync_service]).to receive(:sync_event) do |payload|
        expect(payload[:cal_event_id]).to be_nil
        { sync_status: "synced", cal_event_id: "gcal-2" }
      end

      post_with_csrf("/notices/fp-1/recreate", csrf: csrf, htmx: true)
      expect(deps[:repo].get_notice("fp-1")[:cal_event_id]).to eq("gcal-2")
    end

    it "returns 401 reconnect prompt when Google OAuth raises InvalidGrantError" do
      seed_notice
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token)
        .and_raise(SchoolBell::Auth::InvalidGrantError, "revoked")

      post_with_csrf("/notices/fp-1/approve", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(401)
      expect(last_response.body).to include("Reconnect Google Calendar")
    end

    it "skips a notice via non-HTMX redirect and restores it via HTMX" do
      seed_notice
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/fp-1/skip", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("skipped")

      post_with_csrf("/notices/fp-1/restore", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("pending")
    end

    it "bulk skips only remaining pending notices" do
      seed_notice("fp-1", status: "pending", sync_status: "unsynced")
      seed_notice("fp-2", title: "Cross Country", start_date: "2026-06-15",
                          status: "approved", sync_status: "synced")
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice("fp-1")[:status]).to eq("skipped")
      expect(deps[:repo].get_notice("fp-2")[:status]).to eq("approved")
    end

    it "returns 404 when skipping an unknown notice" do
      csrf = csrf_token_for("/events")
      post_with_csrf("/notices/does-not-exist/skip", csrf: csrf)
      expect(last_response.status).to eq(404)
    end

    it "renders the 5 status toolbar pills with Upcoming active by default" do
      seed_notice("fp-upcoming", status: "pending", start_date: "2099-06-10")
      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('data-status-filter="upcoming" aria-pressed="true"')
      expect(last_response.body).to include('data-status-filter="pending" aria-pressed="false"')
      expect(last_response.body).to include('data-status-filter="approved" aria-pressed="false"')
      expect(last_response.body).to include('data-status-filter="skipped" aria-pressed="false"')
      expect(last_response.body).to include('data-status-filter="past" aria-pressed="false"')
      expect(last_response.body).to include("Show upcoming events")
    end
  end
end
