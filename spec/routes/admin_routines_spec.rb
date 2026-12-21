# frozen_string_literal: true

require "spec_helper"
require_relative "../support/fake_deps"

RSpec.describe "SchoolBell /routines routes" do
  include_context "rack app with fake deps"

  let(:routine_fp) { "a" * 64 }
  let(:sample_routine) do
    {
      fingerprint: routine_fp,
      title: "Library Day",
      year_groups: ["Year 2"],
      days_of_week: ["TU"],
      effective_label: "Term 2",
      start_date: "2026-04-20",
      end_date: "2026-06-26",
      reminder_time: "07:00",
      status: "pending",
      sync_status: "unsynced",
      cal_event_id: nil
    }
  end
  let(:other_year_routine) do
    {
      fingerprint: "b" * 64,
      title: "Senior Choir",
      year_groups: ["Year 6"],
      days_of_week: ["TH"],
      effective_label: "Term 2",
      start_date: "2026-04-20",
      end_date: "2026-06-26",
      reminder_time: "07:30",
      status: "pending",
      sync_status: "unsynced",
      cal_event_id: nil
    }
  end

  context "when unauthenticated" do
    it "redirects GET /routines to /auth/login" do
      get "/routines"
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login")
    end

    it "rejects POST /routines with 401" do
      post "/routines", { "title" => "Sport" }
      expect(last_response.status).to eq(401)
    end
  end

  context "when authenticated" do
    before do
      sign_in_via_callback(mocks[:oauth])
      allow(deps[:repo]).to receive(:get_default_year_groups).and_return(["Year 2"])
      allow(deps[:repo]).to receive(:list_routines).and_return([sample_routine, other_year_routine])
      allow(deps[:repo]).to receive(:get_routine).with(routine_fp).and_return(sample_routine)
      allow(deps[:repo]).to receive(:get_routine).with("f" * 64).and_return(nil)
    end

    it "shows Routines link in the authenticated navigation bar" do
      get "/routines"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('href="/routines"')
      expect(last_response.body).to include(">Routines</a>")
    end

    it "auto-filters GET /routines to family year groups by default" do
      get "/routines"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Library Day")
      expect(last_response.body).not_to include("Senior Choir")
      expect(last_response.body).to include('href="/routines?all=1"')
    end

    it "treats canonical whole-school labels like K-6 as matching defaults and ignores substring 'all'" do
      k6_routine = sample_routine.merge(fingerprint: "c" * 64, title: "K6 Sport", year_groups: ["K-6"])
      small_group = other_year_routine.merge(fingerprint: "d" * 64, title: "Small Group", year_groups: ["Small Group"])
      allow(deps[:repo]).to receive(:list_routines).and_return([k6_routine, small_group])

      get "/routines"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("K6 Sport")
      expect(last_response.body).not_to include("Small Group")
    end

    it "shows all routines when ?all=1 is passed" do
      get "/routines?all=1"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Library Day")
      expect(last_response.body).to include("Senior Choir")
      expect(last_response.body).to include('href="/routines"')
    end

    it "does not contain inline script or style attributes" do
      get "/routines"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to match(/<script(?![^>]*\bsrc=)/i)
      expect(last_response.body).not_to match(/\bstyle\s*=/i)
    end

    it "renders routines with Events-style cards, unified toolbar, and styled edit drawers" do
      get "/routines"
      expect(last_response.status).to eq(200)
      body = last_response.body

      expect(body).to include('class="notice-media"')
      expect(body).to include('class="date-tile')
      expect(body).to include('class="event-icon"')
      expect(body).to include("data-edit-toggle")
      expect(body).to include("data-edit-drawer")
      expect(body).to include('class="form-field')
      expect(body).to include("7:00 AM")
      expect(body).to include("20 Apr")
      expect(body).not_to include('class="edit-details"')
    end

    it "creates a manual routine via POST /routines and sanitizes params" do
      expect(deps[:repo]).to receive(:create_routine) do |attrs|
        expect(attrs["title"]).to eq("Sport Uniform")
        expect(attrs["year_groups"]).to eq(["Year 2", "Year 3"])
        expect(attrs["days_of_week"]).to eq(%w[MO WE])
        expect(attrs["effective_label"]).to eq("Term 2")
        expect(attrs["start_date"]).to eq("2026-04-20")
        expect(attrs["end_date"]).to eq("2026-06-26")
        expect(attrs["reminder_time"]).to eq("07:15")
        sample_routine.merge(title: "Sport Uniform")
      end

      csrf = csrf_token_for("/routines")
      post_with_csrf(
        "/routines",
        {
          "title" => "<b>Sport Uniform</b>",
          "year_groups" => "Year 2, Year 3",
          "days_of_week" => %w[MO WE INVALID],
          "effective_label" => "Term 2",
          "start_date" => "2026-04-20",
          "end_date" => "2026-06-26",
          "reminder_time" => "07:15"
        },
        csrf: csrf
      )
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/routines")
    end

    it "rejects POST /routines/:fp/edit with invalid fingerprint" do
      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/not-a-sha256/edit", { "title" => "Nope" }, csrf: csrf)
      expect(last_response.status).to eq(404)
    end

    it "updates routine fields via POST /routines/:fp/edit and returns HTMX partial" do
      updated = sample_routine.merge(title: "Library Bag Day", reminder_time: "06:45")
      expect(deps[:repo]).to receive(:update_routine_fields).with(
        routine_fp,
        hash_including("title" => "Library Bag Day", "reminder_time" => "06:45")
      ).and_return(updated)

      csrf = csrf_token_for("/routines")
      post_with_csrf(
        "/routines/#{routine_fp}/edit",
        {
          "title" => "Library Bag Day",
          "year_groups" => "Year 2",
          "days_of_week" => ["TU"],
          "effective_label" => "Term 2",
          "start_date" => "2026-04-20",
          "end_date" => "2026-06-26",
          "reminder_time" => "06:45"
        },
        csrf: csrf,
        htmx: true
      )
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Library Bag Day")
      expect(last_response.body).to include("06:45")
    end

    it "syncs a routine via POST /routines/:fp/sync" do
      allow(mocks[:oauth]).to receive(:refresh_access_token).and_return({ access_token: "tok" })
      sync_service = instance_double(SchoolBell::Calendar::SyncService)
      allow(deps[:sync_service_factory]).to receive(:call).and_return(sync_service)
      allow(sync_service).to receive(:sync_routine).with(sample_routine).and_return(
        { sync_status: "created", cal_event_id: "cal-r-1", html_link: "https://calendar.google.com/event" }
      )
      synced = sample_routine.merge(status: "synced", cal_event_id: "cal-r-1", sync_status: "created")
      expect(deps[:repo]).to receive(:update_routine_sync).with(
        routine_fp, status: "synced", cal_event_id: "cal-r-1", sync_status: "created"
      ).and_return(synced)

      csrf = csrf_token_for("/routines")
      post_with_csrf(
        "/routines/#{routine_fp}/sync",
        {},
        csrf: csrf,
        htmx: true
      )
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Library Day")
    end

    it "clears stale cal_event_id when syncing a detached routine so it inserts a new event" do
      detached_routine = sample_routine.merge(sync_status: "detached", cal_event_id: "cal-old")
      allow(deps[:repo]).to receive(:get_routine).with(routine_fp).and_return(detached_routine)
      allow(mocks[:oauth]).to receive(:refresh_access_token).and_return({ access_token: "tok" })
      sync_service = instance_double(SchoolBell::Calendar::SyncService)
      allow(deps[:sync_service_factory]).to receive(:call).and_return(sync_service)
      expect(sync_service).to receive(:sync_routine) do |payload|
        expect(payload[:cal_event_id]).to be_nil
        { sync_status: "synced", cal_event_id: "cal-new", html_link: nil }
      end
      synced = detached_routine.merge(status: "synced", cal_event_id: "cal-new", sync_status: "synced")
      expect(deps[:repo]).to receive(:update_routine_sync).with(
        routine_fp, status: "synced", cal_event_id: "cal-new", sync_status: "synced"
      ).and_return(synced)

      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Library Day")
    end

    it "handles detached sync status via POST /routines/:fp/sync" do
      allow(mocks[:oauth]).to receive(:refresh_access_token).and_return({ access_token: "tok" })
      sync_service = instance_double(SchoolBell::Calendar::SyncService)
      allow(deps[:sync_service_factory]).to receive(:call).and_return(sync_service)
      allow(sync_service).to receive(:sync_routine).with(sample_routine).and_return(
        { sync_status: "detached", cal_event_id: nil, html_link: nil }
      )
      detached = sample_routine.merge(sync_status: "detached")
      expect(deps[:repo]).to receive(:update_routine_sync).with(
        routine_fp, sync_status: "detached"
      ).and_return(detached)

      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/routines")
    end

    it "skips a routine via POST /routines/:fp/skip" do
      skipped = sample_routine.merge(status: "skipped")
      expect(deps[:repo]).to receive(:update_routine_sync).with(routine_fp, status: "skipped").and_return(skipped)

      csrf = csrf_token_for("/routines")
      post_with_csrf(
        "/routines/#{routine_fp}/skip",
        {},
        csrf: csrf,
        htmx: true
      )
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("notice-card-skipped")
      expect(last_response.body).to include("Restore")
    end

    it "restores a routine via POST /routines/:fp/restore" do
      restored = sample_routine.merge(status: "pending")
      expect(deps[:repo]).to receive(:update_routine_sync).with(routine_fp, status: "pending").and_return(restored)

      csrf = csrf_token_for("/routines")
      post_with_csrf(
        "/routines/#{routine_fp}/restore",
        {},
        csrf: csrf,
        htmx: true
      )
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Add to Calendar")
    end

    it "refuses to delete a routine linked to Google Calendar and hides its delete form" do
      synced_routine = sample_routine.merge(status: "synced", sync_status: "created", cal_event_id: "cal-r-1")
      allow(deps[:repo]).to receive(:get_routine).with(routine_fp).and_return(synced_routine)
      allow(deps[:repo]).to receive(:list_routines).and_return([synced_routine])
      expect(deps[:repo]).not_to receive(:delete_routine)

      get "/routines?all=1"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include("action=\"/routines/#{routine_fp}/delete\"")

      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Google Calendar")
      expect(deps[:repo].get_routine(routine_fp)).not_to be_nil
    end

    it "maps a delete-race calendar-link error to 422 and missing routine to 404" do
      csrf = csrf_token_for("/routines")
      allow(deps[:repo]).to receive(:delete_routine).with(routine_fp)
                                                    .and_raise(ArgumentError,
                                                               "Cannot delete a routine linked to Google Calendar")
      post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Google Calendar")

      allow(deps[:repo]).to receive(:delete_routine).with(routine_fp)
                                                    .and_raise(SchoolBell::Store::NotFoundError)
      post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
      expect(last_response.status).to eq(404)
    end

    it "deletes a routine via POST /routines/:fp/delete" do
      expect(deps[:repo]).to receive(:delete_routine).with(routine_fp)

      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/routines")
    end

    it "returns empty 200 when deleting a routine via HTMX" do
      expect(deps[:repo]).to receive(:delete_routine).with(routine_fp)

      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/#{routine_fp}/delete", {}, csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(last_response.body).to eq("")
    end

    it "rejects creating or editing a routine with no selected weekdays" do
      expect(deps[:repo]).not_to receive(:create_routine)
      csrf = csrf_token_for("/routines")

      post_with_csrf(
        "/routines",
        { "title" => "No Days", "year_groups" => "Year 2", "days_of_week" => [],
          "start_date" => "2026-04-20" },
        csrf: csrf, htmx: true
      )
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("weekday")

      expect(deps[:repo]).not_to receive(:update_routine_fields)
      post_with_csrf(
        "/routines/#{routine_fp}/edit",
        { "title" => "No Days", "year_groups" => "Year 2", "days_of_week" => [],
          "start_date" => "2026-04-20" },
        csrf: csrf, htmx: true
      )
      expect(last_response.status).to eq(422)
    end

    it "clears inverted end_date when creating a routine" do
      expect(deps[:repo]).to receive(:create_routine) do |attrs|
        expect(attrs["start_date"]).to eq("2026-11-10")
        expect(attrs["end_date"]).to be_nil
        sample_routine
      end

      csrf = csrf_token_for("/routines")
      post_with_csrf(
        "/routines",
        { title: "Band", days_of_week: ["MO"], start_date: "2026-11-10", end_date: "2026-11-01" },
        csrf: csrf
      )
      expect(last_response.status).to eq(302)
    end

    it "redirects to reconsent when non-HTMX sync fails with InvalidGrantError" do
      allow(mocks[:oauth]).to receive(:refresh_access_token).and_return({ access_token: "tok" })
      sync_service = instance_double(SchoolBell::Calendar::SyncService)
      allow(deps[:sync_service_factory]).to receive(:call).and_return(sync_service)
      allow(sync_service).to receive(:sync_routine).and_raise(SchoolBell::Auth::InvalidGrantError, "expired")

      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/#{routine_fp}/sync", {}, csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/auth/login?reconsent=1")
    end

    it "returns 404 when routine fingerprint does not exist" do
      csrf = csrf_token_for("/routines")
      post_with_csrf("/routines/#{"f" * 64}/skip", {}, csrf: csrf)
      expect(last_response.status).to eq(404)
    end

    it "rejects POST /routines/:fp/skip without CSRF token with 403" do
      post "/routines/#{routine_fp}/skip", {}
      expect(last_response.status).to eq(403)
    end
  end
end
