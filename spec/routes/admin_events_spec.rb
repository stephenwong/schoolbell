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

    let(:fp1) { "a" * 64 }
    let(:fp2) { "b" * 64 }
    let(:fp_non_htmx) { "c" * 64 }

    def seed_notice(fingerprint = fp1, **overrides)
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
        "/notices/#{fp1}/edit",
        { "title" => "P&C AGM", "start_date" => "2026-06-10", "all_day" => "1", "status" => "approved" },
        csrf: csrf, htmx: true
      )
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("P&amp;C AGM")
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
    end

    it "redirects on non-HTMX notice edit" do
      seed_notice(fp_non_htmx, title: "Assembly", start_date: "2026-06-12")
      csrf = csrf_token_for("/events")

      post_with_csrf(
        "/notices/#{fp_non_htmx}/edit",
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

      post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice(fp1)[:cal_event_id]).to eq("gcal-1")
    end

    it "marks a notice detached when Google Calendar returns 404 on approve" do
      seed_notice(status: "approved", sync_status: "synced", cal_event_id: "gcal-1")
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      expect(mocks[:sync_service]).to receive(:sync_event)
        .and_return(sync_status: "detached", cal_event_id: "gcal-1")

      post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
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

      post_with_csrf("/notices/#{fp1}/recreate", csrf: csrf, htmx: true)
      expect(deps[:repo].get_notice(fp1)[:cal_event_id]).to eq("gcal-2")
    end

    it "returns 401 reconnect prompt when Google OAuth raises InvalidGrantError" do
      seed_notice
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token)
        .and_raise(SchoolBell::Auth::InvalidGrantError, "revoked")

      post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(401)
      expect(last_response.body).to include("Reconnect Google Calendar")
    end

    it "skips a notice via non-HTMX redirect and restores it via HTMX" do
      seed_notice
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/#{fp1}/skip", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("skipped")

      post_with_csrf("/notices/#{fp1}/restore", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("pending")
    end

    it "bulk skips only remaining pending notices" do
      seed_notice(fp1, status: "pending", sync_status: "unsynced")
      seed_notice(fp2, title: "Cross Country", start_date: "2026-06-15",
                       status: "approved", sync_status: "synced")
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("skipped")
      expect(deps[:repo].get_notice(fp2)[:status]).to eq("approved")
    end

    it "returns 404 when skipping an unknown notice" do
      csrf = csrf_token_for("/events")
      post_with_csrf("/notices/does-not-exist/skip", csrf: csrf)
      expect(last_response.status).to eq(404)
    end

    it "returns 404 when skipping a valid-format but missing notice" do
      csrf = csrf_token_for("/events")
      post_with_csrf("/notices/#{"f" * 64}/skip", csrf: csrf)
      expect(last_response.status).to eq(404)
    end

    it "strips HTML tags and clears invalid dates/times on notice edit" do
      seed_notice
      csrf = csrf_token_for("/events")

      post_with_csrf(
        "/notices/#{fp1}/edit",
        {
          "title" => "<b>P&C</b> AGM\u0000",
          "start_date" => "not-a-date",
          "end_date" => "2026-99-99",
          "start_time" => "25:99",
          "end_time" => "",
          "location" => "<script>x</script>Hall",
          "year_groups" => "Year 1, <b>Year 2</b>",
          "deadline" => "bad-date"
        },
        csrf: csrf, htmx: true
      )
      expect(last_response.status).to eq(200)
      updated = deps[:repo].get_notice(fp1)
      expect(updated[:title]).to eq("P&C AGM")
      expect(updated[:start_date]).to eq("")
      expect(updated[:end_date]).to be_nil
      expect(updated[:start_time]).to be_nil
      expect(updated[:deadline]).to be_nil
      expect(updated[:year_groups]).to eq(["Year 1", "Year 2"])
    end

    it "returns 422 when approving a notice with a blank start_date" do
      seed_notice(fp1, start_date: "")
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      allow(mocks[:sync_service]).to receive(:sync_event)
        .and_raise(SchoolBell::Calendar::InvalidEventError, "start_date is required")

      post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("start_date is required")
    end

    it "returns 502 with a friendly message when Google Calendar raises SyncError" do
      seed_notice(fp1)
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token).with(sub: "sub-parent-1")
                                                            .and_return(access_token: "ya29.fresh")
      allow(mocks[:sync_service]).to receive(:sync_event)
        .and_raise(SchoolBell::Calendar::SyncError, "network timeout")

      post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(502)
      expect(last_response.body).to include("Could not sync to Google Calendar. Please try again.")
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
