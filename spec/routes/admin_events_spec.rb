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

    it "rejects recreating a notice that is not detached (replayed POST) with 409" do
      seed_notice(status: "approved", sync_status: "synced", cal_event_id: "gcal-2")
      csrf = csrf_token_for("/events")
      expect(mocks[:sync_service]).not_to receive(:sync_event)

      post_with_csrf("/notices/#{fp1}/recreate", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(409)
      expect(last_response.body).to include("not detached")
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

    it "returns 502 for base OAuthError during calendar sync instead of 500" do
      seed_notice
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token)
        .and_raise(SchoolBell::Auth::OAuthError, "token endpoint timed out")

      post_with_csrf("/notices/#{fp1}/approve", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(502)
      expect(last_response.body).to include("Could not sync to Google Calendar. Please try again.")
    end

    it "returns 401 reconnect for token DecryptionError during calendar sync instead of 500" do
      seed_notice
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token)
        .and_raise(SchoolBell::Auth::DecryptionError, "bad token payload")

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

    it "returns 404 and cannot resurrect actions on a merged notice" do
      seed_notice(fp1, title: "Merged Duplicate", status: "merged", merged_into: fp2)
      csrf = csrf_token_for("/events")
      allow(mocks[:oauth]).to receive(:refresh_access_token).and_return(access_token: "ya29.fresh")

      %w[skip restore approve recreate convert_to_routine].each do |action|
        post_with_csrf("/notices/#{fp1}/#{action}", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(404), "expected 404 for #{action}, got #{last_response.status}"
      end
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("merged")
      expect(deps[:repo].list_notices.map { |n| n[:fingerprint] }).not_to include(fp1)
    end

    it "bulk skips many pending notices via batched writes instead of per-notice update_sync calls" do
      20.times do |i|
        seed_notice(format("%064x", i + 1), title: "Pending #{i}", start_date: "2026-06-10", status: "pending")
      end
      csrf = csrf_token_for("/events")
      expect(deps[:repo]).not_to receive(:update_notice_sync)

      post_with_csrf("/notices/skip_remaining", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].list_notices.count { |n| n[:status] == "skipped" }).to eq(20)
    end

    it "handles skip_remaining with no pending notices and non-HTMX redirect" do
      seed_notice(fp1, title: "Approved", status: "approved")
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/skip_remaining", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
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
      expect(last_response.body).to include('data-hide-past-skipped aria-pressed="false" hidden')
      expect(last_response.body).to include("Show upcoming events")
    end

    it "merges a possible duplicate notice into its target via HTMX" do
      seed_notice(fp1, title: "Athletics Day", status: "pending",
                       possible_duplicate_of: fp2, possible_duplicate_title: "Sports Carnival")
      seed_notice(fp2, title: "Sports Carnival", status: "approved", sync_status: "synced")
      csrf = csrf_token_for("/events")
      expect(deps[:repo]).to receive(:merge_notice_into).with(fp1, fp2).and_return(deps[:repo].get_notice(fp2))

      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('id="notice-list"')
      expect(last_response.body).to include('role="status"')
      expect(last_response.body).to include('aria-live="polite"')
      expect(last_response.body).to include("Merged duplicate into Sports Carnival.")
    end

    it "redirects to /events on non-HTMX notice merge" do
      seed_notice(fp1, title: "Athletics Day", status: "pending",
                       possible_duplicate_of: fp2, possible_duplicate_title: "Sports Carnival")
      csrf = csrf_token_for("/events")
      expect(deps[:repo]).to receive(:merge_notice_into).with(fp1, fp2).and_return(nil)

      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.headers["location"]).to end_with("/events")
    end

    it "returns 422 when merging a notice without a valid possible_duplicate_of target" do
      seed_notice(fp1, status: "pending")
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("No merge target")
    end

    it "returns 422 with a clear message when merging an approved source into a pending target" do
      seed_notice(fp1, title: "Approved Event", status: "approved", sync_status: "synced",
                       cal_event_id: "gcal-1", possible_duplicate_of: fp2, possible_duplicate_title: "Pending")
      seed_notice(fp2, title: "Pending Event", status: "pending")
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Google Calendar")
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
    end

    it "returns 422 for a merge cycle instead of 500" do
      seed_notice(fp1, title: "Cycle 1", status: "pending", possible_duplicate_of: fp2)
      seed_notice(fp2, title: "Cycle 2", status: "merged", merged_into: fp1)
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("cycle")
    end

    it "returns 404 when merging into a target notice that does not exist" do
      seed_notice(fp1, status: "pending", possible_duplicate_of: fp2)
      csrf = csrf_token_for("/events")
      allow(deps[:repo]).to receive(:merge_notice_into)
        .with(fp1, fp2)
        .and_raise(SchoolBell::Store::NotFoundError, "missing target")

      post_with_csrf("/notices/#{fp1}/merge", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(404)
      expect(last_response.body).to include("missing target")
    end

    it "renders the Updated in newsletter badge only for approved notices with details_updated" do
      seed_notice(fp1, status: "approved", sync_status: "synced", details_updated: true)
      seed_notice(fp2, title: "Pending Update", status: "pending", details_updated: true)

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body.scan("Updated in newsletter").size).to eq(1)
    end

    it "renders a possible duplicate alert with Merge into existing HTMX button" do
      seed_notice(fp1, title: "Athletics Day", status: "pending",
                       possible_duplicate_of: fp2, possible_duplicate_title: "Sports Carnival")

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Possible duplicate of Sports Carnival")
      expect(last_response.body).to include("Merge into existing")
      expect(last_response.body).to include("hx-post=\"/notices/#{fp1}/merge\"")
      expect(last_response.body).to include('hx-target="#notice-list"')
      expect(last_response.body).to include('hx-swap="outerHTML"')
      expect(last_response.body).to include('hx-disabled-elt="this"')
    end

    it "renders Looks like a routine badge and converts a flagged notice to a routine" do
      seed_notice(fp1, title: "Library Day", start_date: "2026-11-11",
                       year_groups: ["Year 2"], status: "pending", likely_routine: true)

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Looks like a routine")
      expect(last_response.body).to include("Convert to Routine")
      expect(last_response.body).to include("hx-post=\"/notices/#{fp1}/convert_to_routine\"")

      csrf = csrf_token_for("/events")
      post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(200)
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("skipped")

      routines = deps[:repo].list_routines
      expect(routines.size).to eq(1)
      expect(routines.first[:title]).to eq("Library Day")
      expect(routines.first[:days_of_week]).to eq(["WE"])
      expect(routines.first[:year_groups]).to eq(["Year 2"])
    end

    it "redirects to /routines on non-HTMX convert_to_routine and returns 422 on weekend/invalid start_date" do
      seed_notice(fp1, title: "Library Day", start_date: "2026-11-11", status: "pending", likely_routine: true)
      csrf = csrf_token_for("/events")
      post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: false)
      expect(last_response.status).to eq(302)
      expect(last_response.location).to end_with("/routines")

      seed_notice(fp2, title: "Weekend Fair", start_date: "2026-11-14", status: "pending", likely_routine: true)
      post_with_csrf("/notices/#{fp2}/convert_to_routine", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
    end

    it "refuses to convert a synced notice to a routine and hides its Convert button" do
      seed_notice(fp1, title: "Library Day", start_date: "2026-11-11", status: "approved",
                       sync_status: "synced", cal_event_id: "gcal-1", likely_routine: true)

      get "/events"
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include("hx-post=\"/notices/#{fp1}/convert_to_routine\"")

      csrf = csrf_token_for("/events")
      expect(deps[:repo]).not_to receive(:upsert_routine)
      post_with_csrf("/notices/#{fp1}/convert_to_routine", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Google Calendar")
      expect(deps[:repo].get_notice(fp1)[:status]).to eq("approved")
      expect(deps[:repo].list_routines).to be_empty
    end

    it "runs POST /notices/deduplicate and renders a summary banner on /events" do
      seed_notice(fp1, title: "Book Week Parade", start_date: "2026-12-20", status: "pending")
      seed_notice(fp2, title: "Book Week Parade Reminder", start_date: "2026-12-20", status: "pending")
      allow(deps[:notice_deduplicator]).to receive(:run)
        .and_return({ merged: 2, routine_overlaps: 1, flagged: 1 })

      get "/events"
      expect(last_response.body).to include('action="/notices/deduplicate"')
      expect(last_response.body).to include("Clean up duplicates")

      csrf = csrf_token_for("/events")
      post_with_csrf("/notices/deduplicate", csrf: csrf)
      expect(last_response.status).to eq(302)
      expect(last_response.location).to include("/events?dedup_merged=2&dedup_routines=1&dedup_flagged=1")

      get "/events?dedup_merged=2&dedup_routines=1&dedup_flagged=1"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Merged 2 duplicate events")
      expect(last_response.body).to include("1 routine overlap skipped")
      expect(last_response.body).to include("1 flagged to review")
    end

    it "returns 422 with a logged warning when the dedup sweep raises ArgumentError" do
      allow(deps[:notice_deduplicator]).to receive(:run)
        .and_raise(ArgumentError, "Cannot merge an event linked to Google Calendar")
      expect(deps[:logger]).to receive(:warn).with(hash_including(event: "dedup_sweep_rejected"))
      csrf = csrf_token_for("/events")

      post_with_csrf("/notices/deduplicate", csrf: csrf, htmx: true)
      expect(last_response.status).to eq(422)
      expect(last_response.body).to include("Google Calendar")
    end

    it "shows a no-duplicates message when dedup sweep finds nothing" do
      get "/events?dedup_merged=0&dedup_routines=0&dedup_flagged=0"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("No duplicate events found.")

      get "/events?dedup_merged=1&dedup_routines=2&dedup_flagged=abc"
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include("Merged 1 duplicate event")
      expect(last_response.body).to include("2 routine overlaps skipped")
    end

    describe "POST /notices/merge_batch" do
      let(:fp3) { "d" * 64 }

      it "merges selected notices into target via HTMX and sanitizes field overrides" do
        seed_notice(fp1, title: "Athletics Day", status: "pending")
        seed_notice(fp2, title: "Sports Carnival", status: "pending")
        seed_notice(fp3, title: "Athletics Carnival", status: "pending")
        csrf = csrf_token_for("/events")

        post_with_csrf(
          "/notices/merge_batch",
          {
            "target_fingerprint" => fp1,
            "source_fingerprints" => [fp2, fp3, fp1, fp2],
            "title" => "<b>Sports Carnival</b>",
            "location" => "Oval"
          },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('id="notice-list"')
        expect(last_response.body).to include('role="status"')
        expect(last_response.body).to include("Merged 2 events into Sports Carnival.")
        merged = deps[:repo].get_notice(fp1)
        expect(merged[:title]).to eq("Sports Carnival")
        expect(merged[:location]).to eq("Oval")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("merged")
        expect(deps[:repo].get_notice(fp3)[:status]).to eq("merged")
      end

      it "redirects to /events on non-HTMX batch merge" do
        seed_notice(fp1, title: "Athletics Day", status: "pending")
        seed_notice(fp2, title: "Sports Carnival", status: "pending")
        csrf = csrf_token_for("/events")

        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => [fp2] },
          csrf: csrf
        )
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("merged")
      end

      it "reports the missing source notice accurately without merging earlier sources" do
        seed_notice(fp1, title: "Target", status: "pending")
        seed_notice(fp2, title: "Source A", status: "pending")
        missing = "e" * 64
        csrf = csrf_token_for("/events")

        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => [fp2, missing] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(404)
        expect(last_response.body).to include("Source notice #{missing} not found")
        expect(deps[:repo].get_notice(fp2)[:status]).to eq("pending")
      end

      it "returns 422 for invalid target_fingerprint or empty source_fingerprints" do
        csrf = csrf_token_for("/events")
        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => "bad-id", "source_fingerprints" => [fp2] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)

        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => [fp1] },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)
      end

      it "returns 422 for ArgumentError cycle/approved-source errors instead of 500" do
        seed_notice(fp1, title: "Target", status: "pending")
        seed_notice(fp2, title: "Approved Source", status: "approved", sync_status: "synced", cal_event_id: "gcal-1")
        csrf = csrf_token_for("/events")

        post_with_csrf("/notices/merge_batch",
                       { "target_fingerprint" => fp1, "source_fingerprints" => [fp2] },
                       csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
      end

      it "returns 422 when more than 10 source fingerprints are provided" do
        csrf = csrf_token_for("/events")
        too_many = (1..11).map { |i| format("%064x", i) }
        post_with_csrf(
          "/notices/merge_batch",
          { "target_fingerprint" => fp1, "source_fingerprints" => too_many },
          csrf: csrf, htmx: true
        )
        expect(last_response.status).to eq(422)
      end
    end

    describe "POST /notices/:fp/delete" do
      it "deletes a skipped notice via HTMX and returns an empty body" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        csrf = csrf_token_for("/events")
        expect(deps[:repo]).to receive(:delete_notice).with(fp1)

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to eq("")
      end

      it "refuses to delete a skipped notice still linked to Google Calendar" do
        seed_notice(fp1, title: "Synced Assembly", status: "skipped", sync_status: "synced",
                         cal_event_id: "gcal-1")
        csrf = csrf_token_for("/events")
        expect(deps[:repo]).not_to receive(:delete_notice)

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
        expect(last_response.body).to include("Google Calendar")
        expect(deps[:repo].get_notice(fp1)).not_to be_nil
      end

      it "hides Delete for skipped notices still linked to Google Calendar" do
        seed_notice(fp1, title: "Synced Assembly", status: "skipped", sync_status: "synced",
                         cal_event_id: "gcal-1")
        get "/events"
        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include("hx-post=\"/notices/#{fp1}/delete\"")
      end

      it "redirects to /events on non-HTMX delete of a skipped notice" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        csrf = csrf_token_for("/events")
        expect(deps[:repo]).to receive(:delete_notice).with(fp1)

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
      end

      it "returns 422 when deleting a notice that is not skipped" do
        seed_notice(fp1, title: "Active Event", status: "pending")
        csrf = csrf_token_for("/events")

        post_with_csrf("/notices/#{fp1}/delete", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(422)
      end
    end

    describe "POST /notices/clear_skipped" do
      it "shows a no-op message when there are no skipped notices" do
        csrf = csrf_token_for("/events")
        post_with_csrf("/notices/clear_skipped", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("No skipped events to clear.")
      end

      it "deletes all skipped notices via HTMX and returns updated _notice_list" do
        seed_notice(fp1, title: "Old Assembly", status: "skipped")
        csrf = csrf_token_for("/events")
        expect(deps[:repo]).to receive(:delete_skipped_notices).and_return(1)

        post_with_csrf("/notices/clear_skipped", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include('id="notice-list"')
        expect(last_response.body).to include('role="status"')
        expect(last_response.body).to include("Cleared 1 skipped event.")
      end

      it "mentions calendar-linked skipped events were kept when some remain" do
        seed_notice(fp1, title: "Synced Assembly", status: "skipped", sync_status: "synced", cal_event_id: "gcal-1")
        seed_notice(fp2, title: "Plain Skip", status: "skipped")
        csrf = csrf_token_for("/events")

        post_with_csrf("/notices/clear_skipped", csrf: csrf, htmx: true)
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("Cleared 1 skipped event.")
        expect(last_response.body).to include("kept")
        expect(deps[:repo].get_notice(fp1)).not_to be_nil
        expect(deps[:repo].get_notice(fp2)).to be_nil
      end

      it "redirects to /events on non-HTMX clear_skipped" do
        csrf = csrf_token_for("/events")
        expect(deps[:repo]).to receive(:delete_skipped_notices).and_return(2)

        post_with_csrf("/notices/clear_skipped", csrf: csrf)
        expect(last_response.status).to eq(302)
        expect(last_response.headers["location"]).to end_with("/events")
      end
    end
  end
end
